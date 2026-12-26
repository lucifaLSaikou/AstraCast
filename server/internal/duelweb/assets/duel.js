// ============================================================================
// AstraCast · AstroDX Duel Broadcast & Spectator Stage Controller
// URL Params:
//   ?room=CODE         Room invite code to connect to
//   &pass=PASSWORD     Optional room password
//   &mode=director|obs director (default, host AI recognition + controls) | obs (clean overlay)
//   &role=host|viewer  host runs local OCR/Song/Result/Sync & broadcasts to all Flutter/Web viewers
// ============================================================================

const PLAYER_ACCENTS = [
    { main: '#38bdf8', deep: '#0284c7', border: 'rgba(56,189,248,0.62)', glow: 'rgba(56,189,248,0.28)' },
    { main: '#ff5a6e', deep: '#be123c', border: 'rgba(255,90,110,0.62)', glow: 'rgba(255,90,110,0.28)' },
    { main: '#f59e0b', deep: '#b45309', border: 'rgba(245,158,11,0.62)', glow: 'rgba(245,158,11,0.28)' },
    { main: '#c084fc', deep: '#7e22ce', border: 'rgba(192,132,252,0.62)', glow: 'rgba(192,132,252,0.28)' },
    { main: '#34d399', deep: '#047857', border: 'rgba(52,211,153,0.62)', glow: 'rgba(52,211,153,0.28)' },
    { main: '#fb7185', deep: '#9f1239', border: 'rgba(251,113,133,0.62)', glow: 'rgba(251,113,133,0.28)' },
    { main: '#60a5fa', deep: '#1d4ed8', border: 'rgba(96,165,250,0.62)', glow: 'rgba(96,165,250,0.28)' },
    { main: '#facc15', deep: '#a16207', border: 'rgba(250,204,21,0.62)', glow: 'rgba(250,204,21,0.28)' }
];

const DuelStage = {
    mode: 'director',
    role: 'host',
    muteStage: false,
    roomCode: '',
    password: '',

    roomClient: null,
    audioEngine: null,
    visionEngine: null,

    roomSnapshot: null,
    streams: [], // StreamInfo[]
    mediaStreams: new Map(), // streamId -> MediaStream
    cardEls: new Map(),      // streamId -> HTMLElement

    duelState: {
        phase: 'GAMEPLAY',
        song: null,
        livePlayers: {},
        results: {},
        resultsUntilMs: 0,
        syncEnabled: true,
        streamDelaysMs: {},
        audioFocusId: '',
        audioMode: 'SINGLE_FOCUS',
        hostRendererOn: false,
        hostRendererPeerId: '',
        roundNumber: 1
    },

    isActiveEngine: false,
    autoElectTimer: null,
    debugMode: false,
    visionEnabled: true,
    lastLivePushTs: 0,
    livePushTimer: null,
    dirtyLiveStreams: new Set(),

    // Auto-sync multi-stage state machine
    autoSyncRound: 0,
    autoSyncPlayerCount: 0,
    autoSyncAttempt: 0,
    autoSyncTimer: null,
    autoSyncRefined: false,
    syncInFlight: false,
    audioFallbackTimer: null,

    // Auto 5s settlement ranking showcase timers
    SHOWCASE_MS: 5000,
    PARTIAL_FALLBACK_MS: 12000,
    resultsCountdownTimer: null,
    resultsAutoReturnTimer: null,
    partialResultFallbackTimer: null,
    toastTimer: null,
    stageNoticeTimer: null,

    // Multi-player redundancy, health overlays & stage notice dedupe
    currentSongMeta: null,
    lastSongBannerKey: '',
    ghostStreams: new Map(), // streamId -> { info, droppedAtMs, timer }
    streamHealthReasons: new Map(), // streamId -> 'VIDEO_LOST' | 'VIDEO_FROZEN' | 'SCORE_LOST' | ''
    readyNoticeSentForCount: 0,

    async init() {
        const params = new URLSearchParams(window.location.search);
        this.mode = (params.get('mode') || 'director').toLowerCase();
        this.muteStage = params.get('mute') === '1' || params.get('mute') === 'true';
        if (this.mode === 'audio') {
            this.role = 'viewer';
            document.body.classList.add('mode-audio');
        } else {
            // OBS single browser source defaults to `auto` so it can seamlessly drive full-auto
            // AI recognition + sync + 5s ranking when no external director tab is open!
            this.role = (params.get('role') || (this.mode === 'obs' ? 'auto' : 'host')).toLowerCase();
        }
        this.roomCode = (params.get('room') || '').trim().toUpperCase();
        this.password = params.get('pass') || '';

        if (this.mode === 'obs') {
            document.body.classList.add('mode-obs');
        }

        this.fitScale();
        window.addEventListener('resize', () => this.fitScale());

        this.audioEngine = new AstraDuelRTC.DuelAudioSyncEngine();
        this.audioEngine.updateConfig({ muted: this.muteStage });
        const unlock = () => this.audioEngine.resume().then(() => this.refreshAudioUnlockBtn());
        window.addEventListener('pointerdown', unlock, { passive: true });
        window.addEventListener('keydown', unlock, { passive: true });

        this.visionEngine = new AstraDuelVision.DuelVisionEngine({
            getStreams: () => this.collectStreamSources(),
            getAllStreamEntries: () => this._collectAllStreamEntries(),
            hasOfficialSong: () => Boolean(
                this.duelState.song &&
                this.duelState.song.title &&
                this.duelState.song.chartType !== 'CUSTOM' &&
                !String(this.duelState.song.chartId || '').startsWith('CUSTOM')
            ),
            getLockedSong: () => this.duelState.song,
            getCurrentSongMeta: () => this.currentSongMeta,
            onSongDetected: (song, playerName, streamId) => this.handleSongDetected(song, playerName, streamId),
            onLiveScore: (sid, playerName, info) => this.handleLiveScore(sid, playerName, info),
            onResultDetected: (sid, playerName, res) => this.handleResultDetected(sid, playerName, res),
            onScreenState: (sid, state, playStartMs) => this.handleScreenState(sid, state, playStartMs),
            onStreamHealth: (sid, status, reason) => this.handleStreamHealth(sid, status, reason),
            onStatus: (st, msg) => {
                const el = document.getElementById('dockStatus');
                if (el && (st === 'ready' || st === 'error')) el.textContent = `● ${msg}`;
            }
        });

        // Preload official 1,513-song catalog immediately!
        if (this.mode !== 'audio') {
            const count = await this.visionEngine.catalog.load('/api/duel/catalog');
            const cntSpan = document.getElementById('catalogCountSpan');
            if (cntSpan) cntSpan.textContent = String(count);
        }

        if (!this.roomCode) {
            const ds = document.getElementById('dockStatus');
            if (ds) ds.textContent = '● 演示/测试模式（URL 传入 ?room=房间码 即可实时接入）';
            document.getElementById('hdrRoomCode').textContent = 'DEMO';
        } else {
            document.getElementById('hdrRoomCode').textContent = this.roomCode;
            this.connectRoom();
        }

        if (this.role === 'host' && this.visionEnabled && this.mode !== 'audio') {
            this.activateAiEngine();
        }

        this.startVuLoop();
        this.startResultsCountdownLoop();
        if (this.mode === 'obs' || this.mode === 'audio') {
            this.audioEngine.resume().catch(() => {});
        } else {
            this.refreshAudioUnlockBtn();
        }
    },

    activateAiEngine() {
        if (this.isActiveEngine) return;
        this.isActiveEngine = true;
        this.visionEngine.start().catch(() => {});
        if (this.roomClient && this.roomClient.ws && this.roomClient.ws.readyState === WebSocket.OPEN) {
            this.roomClient.sendDuelUpdate({ hostRendererOn: true });
        }
        const ds = document.getElementById('dockStatus');
        if (ds) ds.textContent = '● 全自动 AI 识别与同步运行中';
    },

    maybeElectAutoEngine() {
        if (this.role !== 'auto' || this.isActiveEngine || !this.roomClient) return;
        if (this.duelState.hostRendererOn && this.duelState.hostRendererPeerId &&
            this.duelState.hostRendererPeerId !== this.roomClient.peerId) {
            return; // Another host renderer is already active in this room
        }
        if (this.autoElectTimer) return;
        const jitter = 550 + Math.floor(Math.random() * 550);
        this.autoElectTimer = setTimeout(() => {
            this.autoElectTimer = null;
            if (this.role !== 'auto' || this.isActiveEngine) return;
            const otherActive = this.duelState.hostRendererOn &&
                this.duelState.hostRendererPeerId &&
                this.duelState.hostRendererPeerId !== this.roomClient?.peerId;
            if (!otherActive) {
                this.activateAiEngine();
            }
        }, jitter);
    },

    fitScale() {
        const canvas = document.getElementById('stageCanvas');
        if (!canvas) return;
        const scale = Math.min(window.innerWidth / 1920, window.innerHeight / 1080);
        canvas.style.transform = `scale(${scale})`;
    },

    toast(msg, durationMs = 3000) {
        const el = document.getElementById('toastBanner');
        if (!el) return;
        el.textContent = msg;
        el.classList.remove('hidden');
        if (this.toastTimer) clearTimeout(this.toastTimer);
        this.toastTimer = setTimeout(() => el.classList.add('hidden'), durationMs);
    },

    // ========================================================================
    // Room Connection & Synchronized SFU Media
    // ========================================================================
    connectRoom() {
        this.roomClient = new AstraDuelRTC.DuelRoomClient({
            roomCode: this.roomCode,
            password: this.password,
            displayName: this.mode === 'obs' ? 'OBS 直播舞台引擎' : 'AstroDX 导播渲染引擎',
            platform: 'web',
            synced: true, // Always subscribe to Go SFU synchronized delay-buffered tracks!
            onStatus: (st, msg) => {
                const ds = document.getElementById('dockStatus');
                if (ds) ds.textContent = `● ${msg}`;
                if (st === 'connected') {
                    if (this.isActiveEngine) {
                        this.roomClient.sendDuelUpdate({ hostRendererOn: true });
                    } else if (this.role === 'auto') {
                        this.maybeElectAutoEngine();
                    }
                }
            },
            onRoomState: (snap) => {
                this.roomSnapshot = snap;
                this.streams = snap.streams || [];
                // Clear ghost placeholder if a stream or same player reconnected
                for (const st of this.streams) {
                    if (this.ghostStreams.has(st.streamId)) {
                        this._clearGhostStream(st.streamId);
                    }
                    for (const [gid, g] of Array.from(this.ghostStreams.entries())) {
                        if (g.info?.publisherId && st.publisherId && g.info.publisherId === st.publisherId) {
                            this._clearGhostStream(gid);
                        }
                    }
                }
                document.getElementById('hdrRoomName').textContent = snap.roomName || 'AstroDX 对决房';
                document.getElementById('hdrRoomCode').textContent = snap.roomCode || this.roomCode;
                if (this.role === 'auto' && !this.isActiveEngine) {
                    this.maybeElectAutoEngine();
                }
                this.renderAll();
                this._maybeEmitReadyToStartNotice();
            },
            onDuelState: (state) => {
                this.mergeRemoteDuelState(state);
                if (this.role === 'auto' && !this.isActiveEngine) {
                    this.maybeElectAutoEngine();
                }
                this.renderAll();
            },
            onDuelCommand: (cmd) => {
                if (!this.isActiveEngine || !cmd) return;
                if (cmd.action === 'auto_sync') {
                    this.runAutoSync(false);
                }
            },
            onDuelNotice: (notice) => {
                if (notice) this.showStageNotice(notice);
            },
            onStreamMedia: (streamInfo, mediaStream) => {
                this.mediaStreams.set(streamInfo.streamId, mediaStream);
                if (mediaStream.getAudioTracks().length > 0) {
                    this.audioEngine.attachStream(streamInfo.streamId, mediaStream);
                    this._ensureAudioFocus(false);
                    this.refreshAudioUnlockBtn();
                }
                this.renderGrid();
                this.renderAudioOnlyStage();
            },
            onStreamRemoved: (streamId) => {
                const prevInfo = this.streams.find(s => s.streamId === streamId)
                    || this.roomSnapshot?.streams?.find(s => s.streamId === streamId);
                const lp = (this.duelState.livePlayers || {})[streamId];
                const wasMidGame = (this.duelState.phase === 'GAMEPLAY') && lp && (lp.screenState === 'PLAYING' || lp.rate > 0);
                this.mediaStreams.delete(streamId);
                this.audioEngine.detachStream(streamId);
                this.visionEngine?.visualSync?.removeStream(streamId);
                if (wasMidGame && prevInfo) {
                    this._keepGhostStream(streamId, prevInfo);
                }
                this._ensureAudioFocus(true);
                this.renderGrid();
                this.renderAudioOnlyStage();
            },
            onError: (err) => this.toast('⚠ ' + err, 4000)
        });
        this.roomClient.connect();
    },

    mergeRemoteDuelState(remote) {
        if (!remote) return;
        const prevRound = this.duelState.roundNumber || 1;
        this.duelState = {
            ...this.duelState,
            ...remote,
            livePlayers: { ...(remote.livePlayers || {}) },
            results: { ...(remote.results || {}) },
            streamDelaysMs: { ...(remote.streamDelaysMs || {}) }
        };
        if ((remote.roundNumber || 1) !== prevRound) {
            this.visionEngine.resetRound({ requireLeaveResult: true });
            this._clearAutoTimers();
            this._clearAllGhostStreams();
            this.currentSongMeta = null;
            this.streamHealthReasons.clear();
            this.autoSyncRound = 0;
            this.autoSyncPlayerCount = 0;
            this.autoSyncAttempt = 0;
            this.autoSyncRefined = false;
        }
        this.audioEngine.updateConfig({
            mode: this.duelState.audioMode || 'SINGLE_FOCUS',
            focusStreamId: this.duelState.audioFocusId || null,
            muted: this.muteStage
        });
        this.renderAudioOnlyStage();
    },

    // ========================================================================
    // Rendering: Header, Dynamic 1v1v1... Grid, Per-Player Score Bars, Song & Results
    // ========================================================================
    _ensureAudioFocus(broadcastIfChanged = false) {
        if (!this.audioEngine) return;
        const cur = this.duelState.audioFocusId;
        const curHealthy = cur && this.audioEngine.tracks.has(cur) &&
            (this.duelState.livePlayers?.[cur]?.streamStatus !== 'RECONNECTING');
        if (curHealthy) {
            this.audioEngine.updateConfig({ mode: 'SINGLE_FOCUS', focusStreamId: cur, muted: this.muteStage });
            return;
        }
        // Pick first healthy stream carrying audio
        let next = '';
        for (const sid of this.audioEngine.tracks.keys()) {
            if (this.duelState.livePlayers?.[sid]?.streamStatus !== 'RECONNECTING') {
                next = sid;
                break;
            }
        }
        if (!next) {
            next = this.audioEngine.tracks.keys().next().value || '';
        }
        if (next && next !== cur) {
            this.duelState.audioFocusId = next;
            this.duelState.audioMode = 'SINGLE_FOCUS';
            this.audioEngine.updateConfig({ mode: 'SINGLE_FOCUS', focusStreamId: next, muted: this.muteStage });
            if (broadcastIfChanged && this.isActiveEngine && this.roomClient) {
                this.roomClient.sendDuelUpdate({ audioFocusId: next, audioMode: 'SINGLE_FOCUS' });
            }
        }
    },

    renderAll() {
        this.renderHeader();
        this.renderSceneVisibility();
        this.renderGrid();
        this.renderSongBanner();
        this.renderResultsBoard();
        this.renderAudioOnlyStage();
    },

    renderAudioOnlyStage() {
        if (this.mode !== 'audio') return;
        const focusId = this.audioEngine ? this.audioEngine.getActiveFocusId() : null;
        const st = focusId ? this.streams.find(s => s.streamId === focusId) : null;
        const nameEl = document.getElementById('aosFocusName');
        const syncEl = document.getElementById('aosSyncText');
        const songEl = document.getElementById('aosSongText');
        if (nameEl) nameEl.textContent = st ? `主音频：${st.publisherName || st.title}` : '等待带音频选手接入...';
        if (syncEl) {
            const d = focusId ? Number((this.duelState.streamDelaysMs || {})[focusId] ?? st?.syncDelayMs ?? 0) : 0;
            syncEl.textContent = `SYNC +${(d / 1000).toFixed(2)}s`;
        }
        if (songEl) songEl.textContent = this.duelState.song?.title || '待机';
    },

    renderHeader() {
        const n = this.streams.length;
        let versusText = '1v1';
        if (n <= 1) versusText = n === 1 ? 'SOLO' : '1v1';
        else versusText = Array(n).fill('1').join('v');
        document.getElementById('versusBadge').textContent = versusText;
        document.getElementById('roundBadge').textContent = `ROUND #${this.duelState.roundNumber || 1}`;

        const delays = Object.values(this.duelState.streamDelaysMs || {});
        const maxDelay = delays.length ? Math.max(...delays) : 0;
        const syncEl = document.getElementById('syncBadge');
        if (maxDelay > 0) {
            syncEl.className = 'status-chip synced';
            syncEl.textContent = `⚡ 画面已同步 (最大补偿 +${(maxDelay / 1000).toFixed(2)}s)`;
        } else {
            syncEl.className = 'status-chip';
            syncEl.textContent = `⚡ LIVE · ${n} 人在线`;
        }

        const isRes = (this.duelState.phase || 'GAMEPLAY') === 'RESULTS';
        const phaseEl = document.getElementById('phaseBadge');
        phaseEl.className = 'status-chip ' + (isRes ? 'results-chip' : '');
        phaseEl.textContent = isRes ? '🏆 结算排名' : '🎮 个人对决中';

        document.getElementById('btnScenePlay')?.classList.toggle('active', !isRes);
        document.getElementById('btnSceneResults')?.classList.toggle('active', isRes);
    },

    renderSceneVisibility() {
        const isRes = (this.duelState.phase || 'GAMEPLAY') === 'RESULTS';
        // Never apply display:none to #sceneGameplay — Chromium permanently freezes <video> frames when hidden!
        document.getElementById('sceneGameplay')?.classList.toggle('under-results', isRes);
        document.getElementById('sceneResults')?.classList.toggle('results-visible', isRes);
    },

    _keepGhostStream(streamId, info) {
        this._clearGhostStream(streamId);
        const timer = setTimeout(() => {
            this._clearGhostStream(streamId);
            this.renderGrid();
        }, 25000);
        this.ghostStreams.set(streamId, { info, droppedAtMs: Date.now(), timer });
    },

    _clearGhostStream(streamId) {
        const g = this.ghostStreams.get(streamId);
        if (g) {
            if (g.timer) clearTimeout(g.timer);
            this.ghostStreams.delete(streamId);
        }
    },

    _clearAllGhostStreams() {
        for (const g of this.ghostStreams.values()) {
            if (g.timer) clearTimeout(g.timer);
        }
        this.ghostStreams.clear();
    },

    _getDisplayStreams() {
        const activeIds = new Set(this.streams.map(s => s.streamId));
        const list = this.streams.slice();
        for (const [gid, g] of this.ghostStreams.entries()) {
            if (!activeIds.has(gid) && g.info) {
                list.push({ ...g.info, _isGhost: true });
            }
        }
        return list;
    },

    _healthOverlayCopy(reason, isGhost) {
        if (isGhost || reason === 'VIDEO_LOST') {
            return { title: '正在重连玩家画面...', sub: '连接中断，持续等待信号恢复后自动同步进度' };
        }
        if (reason === 'VIDEO_FROZEN') {
            return { title: '画面暂时卡顿 · 加载中', sub: '已暂停显示冻结帧，恢复后立即同步成绩与进度' };
        }
        if (reason === 'SCORE_LOST') {
            return { title: '正在重新识别成绩...', sub: '暂未检测到达成率数字，后台持续监测中' };
        }
        return { title: '正在恢复连接...', sub: '持续监测玩家画面中' };
    },

    renderGrid() {
        const grid = document.getElementById('duelGrid');
        const displayStreams = this._getDisplayStreams();
        const n = displayStreams.length;
        if (n === 0) {
            grid.className = 'duel-grid count-1';
            if (!document.getElementById('emptyArena')) {
                grid.innerHTML = `
                    <div class="empty-arena" id="emptyArena">
                        <div class="empty-arena-icon">✦</div>
                        <h2>AstroDX 个人对决观战舞台已就绪</h2>
                        <p>等待选手在 AstraCast 房间内开启屏幕投映。支持 1v1、1v1v1、1v1v1v1… 任意人数自动排版，开曲时自动捕获封面匹配官方 1,513 首曲库、实时追踪 101% 达成率、自动同步不同起手时间并在完曲后渲染结算排名！</p>
                    </div>`;
                this.cardEls.clear();
            }
            return;
        }

        const countCls = n <= 8 ? `count-${n}` : 'count-many';
        grid.className = `duel-grid ${countCls}`;
        const empty = document.getElementById('emptyArena');
        if (empty) empty.remove();

        // Remove stale cards
        const activeIds = new Set(displayStreams.map(s => s.streamId));
        for (const [sid, el] of this.cardEls.entries()) {
            if (!activeIds.has(sid)) {
                el.remove();
                this.cardEls.delete(sid);
            }
        }

        // Compute live ranking across all displayed players (individual, no teams!)
        const ranked = displayStreams.map(st => {
            const lp = (this.duelState.livePlayers || {})[st.streamId];
            const res = (this.duelState.results || {})[st.streamId];
            const rate = res ? Number(res.achievement) : (lp && lp.rate > 0 ? Number(lp.rate) : null);
            return { streamId: st.streamId, rate };
        }).sort((a, b) => (b.rate ?? -1) - (a.rate ?? -1));

        const rankMap = new Map();
        const leaderRate = ranked.length > 0 && ranked[0].rate !== null ? ranked[0].rate : null;
        ranked.forEach((item, i) => {
            rankMap.set(item.streamId, item.rate !== null ? i + 1 : 0);
        });

        // Create/Update each player's card cleanly without destroying <video> elements!
        displayStreams.forEach((st, idx) => {
            const sid = st.streamId;
            const accent = PLAYER_ACCENTS[idx % PLAYER_ACCENTS.length];
            let card = this.cardEls.get(sid);
            if (!card) {
                card = document.createElement('div');
                card.className = 'player-card';
                card.dataset.streamId = sid;
                card.style.setProperty('--accent-main', accent.main);
                card.style.setProperty('--accent-deep', accent.deep);
                card.style.setProperty('--accent-border', accent.border);
                card.style.setProperty('--accent-glow', accent.glow);
                card.innerHTML = `
                    <div class="pov-video-wrap" onclick="DuelStage.focusAudio('${sid}')">
                        <video class="pov-video" autoplay muted playsinline></video>
                        <div class="pov-reconnect-overlay">
                            <div class="cosmic-spinner"></div>
                            <div class="pov-reconnect-title">正在重连玩家画面...</div>
                            <div class="pov-reconnect-sub">持续等待信号恢复后自动同步进度</div>
                        </div>
                        <div class="pov-overlay-top">
                            <div class="pov-overlay-left">
                                <span class="rank-pill">#-</span>
                                <span class="mini-chip audio-chip hidden"></span>
                            </div>
                            <div class="pov-overlay-right">
                                <span class="mini-chip state-chip hidden"></span>
                                <span class="mini-chip sync-chip">LIVE</span>
                            </div>
                        </div>
                        <div class="pov-diff-corner hidden"></div>
                    </div>
                    <div class="pov-score-dock">
                        <div class="dock-top-row">
                            <div class="dock-player-meta">
                                <span class="player-accent-dot"></span>
                                <span class="dock-player-name"></span>
                                <span class="dock-gap-tag"></span>
                            </div>
                            <div class="dock-score-readout">
                                <span class="dock-rate-num">--.----%</span>
                                <span class="dock-delta-num"></span>
                            </div>
                        </div>
                        <div class="player-score-bar-track">
                            <div class="player-score-bar-fill" style="width: 0%"></div>
                        </div>
                        <div class="dock-sync-controls">
                            <span class="sync-label">画面同步延迟: 0ms</span>
                            <div class="sync-nudge-group">
                                <button class="nudge-btn" onclick="event.stopPropagation(); DuelStage.nudgeDelay('${sid}', -200)">-200ms</button>
                                <button class="nudge-btn" onclick="event.stopPropagation(); DuelStage.nudgeDelay('${sid}', -50)">-50ms</button>
                                <button class="nudge-btn" onclick="event.stopPropagation(); DuelStage.nudgeDelay('${sid}', 50)">+50ms</button>
                                <button class="nudge-btn" onclick="event.stopPropagation(); DuelStage.nudgeDelay('${sid}', 200)">+200ms</button>
                            </div>
                        </div>
                    </div>`;
                grid.appendChild(card);
                this.cardEls.set(sid, card);
            }

            // Bind WebRTC media stream (and keep paused elements alive after overlay transitions)
            const videoEl = card.querySelector('.pov-video');
            const ms = this.mediaStreams.get(sid);
            if (!st._isGhost && ms && ms.getVideoTracks().length > 0) {
                if (videoEl.srcObject !== ms) {
                    videoEl.srcObject = ms;
                }
                if (videoEl.paused) {
                    videoEl.play().catch(() => {});
                }
            }

            // Update score, rank & per-player score bar directly beneath this player's window!
            const lp = (this.duelState.livePlayers || {})[sid] || null;
            const res = (this.duelState.results || {})[sid] || null;
            const rate = res ? Number(res.achievement) : (lp && lp.rate > 0 ? Number(lp.rate) : null);
            const rank = rankMap.get(sid) || 0;
            const isLeader = rank === 1 && rate !== null;

            // Show frosted cosmic loading overlay whenever stream dropped/froze/lost score during gameplay
            const isStalled = Boolean(st._isGhost) || (!res && lp && lp.streamStatus === 'RECONNECTING');
            const overlayEl = card.querySelector('.pov-reconnect-overlay');
            if (overlayEl) {
                overlayEl.classList.toggle('active', Boolean(isStalled));
                if (isStalled) {
                    const copy = this._healthOverlayCopy(this.streamHealthReasons.get(sid) || '', Boolean(st._isGhost));
                    overlayEl.querySelector('.pov-reconnect-title').textContent = copy.title;
                    overlayEl.querySelector('.pov-reconnect-sub').textContent = copy.sub;
                }
            }

            card.classList.toggle('is-leader', isLeader);
            card.querySelector('.dock-player-name').textContent = st.publisherName || st.title || `选手 ${idx + 1}`;

            const rankEl = card.querySelector('.rank-pill');
            rankEl.textContent = rank > 0 ? `#${rank}` : `P${idx + 1}`;
            rankEl.className = 'rank-pill' + (rank >= 1 && rank <= 3 ? ` rank-${rank}` : '');

            const rateEl = card.querySelector('.dock-rate-num');
            const deltaEl = card.querySelector('.dock-delta-num');
            const gapEl = card.querySelector('.dock-gap-tag');
            const fillEl = card.querySelector('.player-score-bar-fill');

            if (rate !== null) {
                rateEl.textContent = rate.toFixed(4) + '%';
                const loss = rate - 101.0;
                deltaEl.textContent = (loss >= -0.00005 ? '-0.0000%' : loss.toFixed(4) + '%');
                deltaEl.classList.toggle('perfect', Math.abs(loss) < 0.0005);

                if (isLeader) {
                    gapEl.textContent = '👑 #1 领先';
                    gapEl.className = 'dock-gap-tag leader';
                } else if (leaderRate !== null) {
                    gapEl.textContent = (rate - leaderRate).toFixed(4) + '%';
                    gapEl.className = 'dock-gap-tag';
                } else {
                    gapEl.textContent = '';
                }

                // High-sensitivity visual progress bar: focuses dynamic range across 94%..101% so close battles look dramatic!
                const normPct = rate >= 94.0
                    ? 24 + ((rate - 94.0) / 7.0) * 76
                    : Math.max(4, (rate / 94.0) * 24);
                fillEl.style.width = `${Math.max(4, Math.min(100, normPct)).toFixed(1)}%`;
            } else {
                rateEl.textContent = '101.0000%';
                deltaEl.textContent = 'READY';
                deltaEl.classList.add('perfect');
                gapEl.textContent = '';
                gapEl.className = 'dock-gap-tag';
                fillEl.style.width = '100%';
            }

            // Delay sync indicator
            const delayMs = Number((this.duelState.streamDelaysMs || {})[sid] ?? st.syncDelayMs ?? 0);
            const syncChip = card.querySelector('.sync-chip');
            if (delayMs > 0) {
                syncChip.className = 'mini-chip sync-chip sync-delayed';
                syncChip.textContent = `SYNC +${(delayMs / 1000).toFixed(2)}s`;
            } else {
                syncChip.className = 'mini-chip sync-chip';
                syncChip.textContent = `LIVE ${st.fps || 60}fps`;
            }
            card.querySelector('.sync-label').textContent = `画面同步延迟: ${delayMs}ms`;

            // Screen state chip (INTRO / PLAYING / RESULT)
            const screenState = res ? 'RESULT' : (lp && lp.screenState ? lp.screenState : '');
            const stChip = card.querySelector('.state-chip');
            if (screenState === 'INTRO') {
                stChip.className = 'mini-chip state-chip state-intro';
                stChip.textContent = '♪ 载入曲目';
            } else if (screenState === 'RESULT') {
                stChip.className = 'mini-chip state-chip state-result';
                stChip.textContent = '✓ 已完曲结算';
            } else {
                stChip.className = 'mini-chip state-chip hidden';
            }

            // Per-player difficulty & level corner badge (supports >2 players playing different diffs!)
            const pDiff = res?.difficulty || lp?.difficulty || '';
            const pLv = res?.level || lp?.level || (pDiff && this.duelState.song?.levels?.[pDiff]) || '';
            const diffCorner = card.querySelector('.pov-diff-corner');
            if (diffCorner) {
                if (pDiff) {
                    const shortDiff = pDiff === 'Re:Master' ? 'Re:M' : pDiff.toUpperCase();
                    diffCorner.textContent = `${shortDiff} ${pLv}`.trim();
                    diffCorner.className = 'pov-diff-corner ' + this._diffClass(pDiff);
                } else {
                    diffCorner.className = 'pov-diff-corner hidden';
                }
            }

            // Audio chip
            const hasAudio = !!(ms && ms.getAudioTracks().length > 0);
            const activeFocusId = this.audioEngine.getActiveFocusId();
            const isFocus = this.audioEngine.config.mode === 'MIX_SYNC'
                ? hasAudio
                : (activeFocusId === sid);
            const audioChip = card.querySelector('.audio-chip');
            if (hasAudio && isFocus) {
                audioChip.className = 'mini-chip audio-chip audio-on';
                audioChip.innerHTML = `${this.muteStage ? '🔇' : '🔊'} 主音频 <span class="vu-bars" data-vu="${sid}"><i class="vu-bar"></i><i class="vu-bar"></i><i class="vu-bar"></i><i class="vu-bar"></i></span>`;
            } else if (hasAudio) {
                audioChip.className = 'mini-chip audio-chip';
                audioChip.textContent = '🔈 点画面切音';
            } else {
                audioChip.className = 'mini-chip audio-chip hidden';
            }
        });
    },

    _renderDiffConstStrip(containerEl, song) {
        if (!containerEl) return;
        const levels = (song && song.levels && typeof song.levels === 'object') ? song.levels : {};
        const order = [
            { key: 'Basic', short: 'BAS', cls: 'diff-basic' },
            { key: 'Advanced', short: 'ADV', cls: 'diff-advanced' },
            { key: 'Expert', short: 'EXP', cls: 'diff-expert' },
            { key: 'Master', short: 'MAS', cls: 'diff-master' },
            { key: 'Re:Master', short: 'Re:M', cls: 'diff-remaster' }
        ];
        const activeDiffs = new Set();
        for (const st of this.streams) {
            const d = this.duelState.results?.[st.streamId]?.difficulty
                || this.duelState.livePlayers?.[st.streamId]?.difficulty || '';
            if (d) activeDiffs.add(d);
        }
        if (activeDiffs.size === 0 && song?.difficulty) {
            activeDiffs.add(song.difficulty);
        }
        const entries = order.filter(o => levels[o.key]);
        if (entries.length === 0 && song && (song.difficulty || song.level)) {
            const dCls = this._diffClass(song.difficulty);
            containerEl.innerHTML = `<div class="diff-const-chip ${dCls || 'diff-master'} is-playing"><span class="dc-label">${this._esc((song.difficulty || 'MAS').replace('Re:Master', 'Re:M').slice(0, 4).toUpperCase())}</span><span class="dc-lv">${this._esc(song.level || '-')}</span></div>`;
            containerEl.classList.remove('hidden');
            return;
        }
        if (entries.length === 0) {
            containerEl.innerHTML = '';
            containerEl.classList.add('hidden');
            return;
        }
        containerEl.innerHTML = entries.map(o => {
            const playing = activeDiffs.has(o.key) ? ' is-playing' : '';
            return `<div class="diff-const-chip ${o.cls}${playing}"><span class="dc-label">${o.short}</span><span class="dc-lv">${this._esc(String(levels[o.key]))}</span></div>`;
        }).join('');
        containerEl.classList.remove('hidden');
    },

    renderSongBanner() {
        const song = this.duelState.song;
        const img = document.getElementById('npJacketImg');
        const ph = document.getElementById('npJacketPlaceholder');
        const blur = document.getElementById('npBgBlur');
        const typePill = document.getElementById('npTypePill');
        const diffStrip = document.getElementById('npDiffStrip');

        if (!song || !song.title) {
            document.getElementById('npTitle').textContent = '等待选手进入歌曲加载界面（自动识曲）...';
            document.getElementById('npArtist').textContent = '-';
            document.getElementById('npCharter').textContent = '-';
            document.getElementById('npBpm').textContent = '-';
            document.getElementById('npSource').textContent = '自动识曲待命';
            img.classList.add('hidden');
            ph.classList.remove('hidden');
            typePill.classList.add('hidden');
            this._renderDiffConstStrip(diffStrip, null);
            blur.style.backgroundImage = '';
            return;
        }

        document.getElementById('npTitle').textContent = song.title;
        document.getElementById('npArtist').textContent = song.artist || '-';
        document.getElementById('npCharter').textContent = song.charter || '-';
        document.getElementById('npBpm').textContent = song.bpm ? `${song.bpm}` : '-';
        document.getElementById('npSource').textContent = song.detectedBy || '自动识曲锁定';

        if (song.chartType) {
            typePill.textContent = song.chartType;
            typePill.className = 'np-type-pill ' + (song.chartType === 'ST' ? 'type-st' : (song.chartType === 'CUSTOM' ? 'type-custom' : ''));
        } else {
            typePill.classList.add('hidden');
        }

        this._renderDiffConstStrip(diffStrip, song);

        if (song.coverUrl) {
            img.src = song.coverUrl;
            img.classList.remove('hidden');
            ph.classList.add('hidden');
            blur.style.backgroundImage = `url('${song.coverUrl}')`;
        } else {
            img.classList.add('hidden');
            ph.classList.remove('hidden');
            blur.style.backgroundImage = '';
        }

        const focusId = this.audioEngine?.getActiveFocusId();
        const focusStream = focusId ? this.streams.find(s => s.streamId === focusId) : null;
        document.getElementById('npAudioMode').textContent = focusStream
            ? `${this.muteStage ? '舞台静音' : '主音频'} · ${focusStream.publisherName}`
            : '等待音频';

        const songKey = `${song.chartId || ''}|${song.title}`;
        if (songKey !== this.lastSongBannerKey) {
            this.lastSongBannerKey = songKey;
            const bar = document.querySelector('.now-playing-bar');
            if (bar) {
                bar.classList.remove('song-swapped');
                void bar.offsetWidth;
                bar.classList.add('song-swapped');
            }
        }
    },

    renderResultsBoard() {
        const song = this.duelState.song;
        const heroJacket = document.getElementById('resHeroJacket');
        const heroBg = document.getElementById('resHeroBg');
        const heroDiffStrip = document.getElementById('resHeroDiffStrip');
        document.getElementById('resHeroBadge').textContent = `ROUND #${this.duelState.roundNumber || 1} · FINAL RANKING`;

        if (song && song.title) {
            document.getElementById('resHeroTitle').textContent = song.title;
            document.getElementById('resHeroSub').textContent =
                `${song.artist || ''}${song.charter ? ' · Charter: ' + song.charter : ''}${song.bpm ? ' · BPM ' + song.bpm : ''}`;
            if (song.coverUrl) {
                heroJacket.src = song.coverUrl;
                heroJacket.classList.remove('hidden');
                heroBg.style.backgroundImage = `url('${song.coverUrl}')`;
            } else {
                heroJacket.classList.add('hidden');
                heroBg.style.backgroundImage = '';
            }
            this._renderDiffConstStrip(heroDiffStrip, song);
        } else {
            document.getElementById('resHeroTitle').textContent = 'AstroDX 个人对决最终结算排名';
            document.getElementById('resHeroSub').textContent = '按最终达成率与 DX Score 自动排序';
            heroJacket.classList.add('hidden');
            this._renderDiffConstStrip(heroDiffStrip, null);
        }

        const board = document.getElementById('resultsBoard');
        const entries = Object.values(this.duelState.results || {}).sort((a, b) => {
            if (Math.abs((b.achievement || 0) - (a.achievement || 0)) > 1e-6) {
                return (b.achievement || 0) - (a.achievement || 0);
            }
            return (b.dxScore || 0) - (a.dxScore || 0);
        });
        board.classList.toggle('many-rows', entries.length >= 3);

        if (entries.length === 0) {
            board.innerHTML = `
                <div class="empty-arena">
                    <div class="empty-arena-icon">🏆</div>
                    <h2>等待识别玩家结算页面...</h2>
                    <p>当玩家完成游玩进入 AstroDX 结算页面时，AI 视觉引擎将自动抓取最终达成率、Rank、Critical / Perfect / Great / Good / Miss、Early / Late 与 DX Score，并在此生成最终排名！</p>
                </div>`;
            return;
        }

        const topAch = entries[0].achievement || 100;
        board.innerHTML = entries.map((r, i) => {
            const rank = i + 1;
            const rankCls = rank <= 3 ? `rank-${rank}` : '';
            const gapStr = i === 0 ? '🏆 WINNER' : `${(r.achievement - topAch).toFixed(4)}%`;
            const barPct = Math.max(8, Math.min(100, r.achievement >= 94 ? 22 + ((r.achievement - 94) / 7) * 78 : (r.achievement / 94) * 22));
            const badgeCls = r.comboBadge ? 'badge-' + r.comboBadge.toLowerCase().replace('+', '-plus') : '';
            const rDiff = r.difficulty || this.duelState.livePlayers?.[r.streamId]?.difficulty || '';
            const rLv = r.level || this.duelState.livePlayers?.[r.streamId]?.level || (rDiff && song?.levels?.[rDiff]) || '';
            const diffBadge = rDiff
                ? `<span class="res-diff-badge ${this._diffClass(rDiff)}">${this._esc((rDiff === 'Re:Master' ? 'Re:M' : rDiff.toUpperCase()) + (rLv ? ' ' + rLv : ''))}</span>`
                : '';
            return `
            <div class="result-row ${rankCls}" style="--row-idx:${i}">
                <div class="res-rank-col">
                    ${rank === 1 ? '<div class="res-crown">👑</div>' : ''}
                    <div class="res-rank-num">#${rank}</div>
                </div>
                <div class="res-player-col">
                    <div class="res-player-name">${this._esc(r.playerName || '选手')}</div>
                    <div class="res-badges-row">
                        ${diffBadge}
                        ${r.comboBadge ? `<span class="combo-badge ${badgeCls}">${this._esc(r.comboBadge)}</span>` : ''}
                        <span class="dock-gap-tag ${rank === 1 ? 'leader' : ''}">${gapStr}</span>
                    </div>
                </div>
                <div class="res-score-col">
                    <div>
                        <div class="res-ach-val">${Number(r.achievement || 0).toFixed(4)}%</div>
                        <div class="res-ach-gap">LOSS ${(Number(r.achievement || 0) - 101).toFixed(4)}%</div>
                    </div>
                    <div class="res-rank-letter">${this._esc(r.rank || AstraDuelVision.computeRankFromRate(r.achievement || 0))}</div>
                </div>
                <div class="res-judgements-col">
                    <div class="judge-pills-row">
                        <span class="j-pill j-crit">CRITICAL <strong>${r.critical ?? 0}</strong></span>
                        <span class="j-pill j-perf">PERFECT <strong>${r.perfect ?? 0}</strong></span>
                        <span class="j-pill j-grt">GREAT <strong>${r.great ?? 0}</strong></span>
                        <span class="j-pill j-good">GOOD <strong>${r.good ?? 0}</strong></span>
                        <span class="j-pill j-miss">MISS <strong>${r.miss ?? 0}</strong></span>
                    </div>
                    <div class="fluct-row">
                        <span class="fluct-early">EARLY ${r.early ?? 0}</span>
                        <span class="fluct-late">LATE ${r.late ?? 0}</span>
                        <div class="res-bar-track"><div class="res-bar-fill" style="width:${barPct.toFixed(1)}%"></div></div>
                    </div>
                </div>
                <div class="res-dx-col">
                    <div class="res-dx-label">DX SCORE</div>
                    <div class="res-dx-val">${r.dxScore ?? 0}</div>
                </div>
            </div>`;
        }).join('');
    },

    _diffClass(diff) {
        const d = (diff || '').toLowerCase();
        if (d.includes('re')) return 'diff-remaster';
        if (d.includes('exp')) return 'diff-expert';
        if (d.includes('adv')) return 'diff-advanced';
        if (d.includes('bas')) return 'diff-basic';
        return '';
    },

    // ========================================================================
    // Vision Engine Event Callbacks (Auto Song / Score / Results / Visual Sync)
    // ========================================================================
    collectStreamSources() {
        const out = [];
        for (const st of this.streams) {
            const card = this.cardEls.get(st.streamId);
            const video = card ? card.querySelector('.pov-video') : null;
            if (video && video.videoWidth > 40 && video.readyState >= 2) {
                out.push({ streamId: st.streamId, playerName: st.publisherName || st.title, element: video });
            }
        }
        return out;
    },

    _collectAllStreamEntries() {
        const out = [];
        for (const st of this.streams) {
            const card = this.cardEls.get(st.streamId);
            const video = card ? card.querySelector('.pov-video') : null;
            out.push({ streamId: st.streamId, playerName: st.publisherName || st.title, element: video });
        }
        return out;
    },

    handleStreamHealth(streamId, status, reason) {
        const st = this.streams.find(s => s.streamId === streamId);
        const existing = (this.duelState.livePlayers || {})[streamId] || {
            streamId,
            playerName: st ? st.publisherName : streamId,
            rate: 101.0,
            deltaFrom101: 0,
            delayMs: (this.duelState.streamDelaysMs || {})[streamId] || 0
        };
        existing.streamStatus = status === 'OK' ? 'OK' : 'RECONNECTING';
        existing.updatedAtMs = Date.now();
        this.duelState.livePlayers[streamId] = existing;
        if (status === 'OK') {
            this.streamHealthReasons.delete(streamId);
        } else {
            this.streamHealthReasons.set(streamId, reason || 'VIDEO_FROZEN');
        }
        this.renderGrid();

        if (this.isActiveEngine && this.roomClient) {
            this.dirtyLiveStreams.add(streamId);
            this._scheduleLiveScoreFlush();

            if (status === 'RECONNECTING') {
                // Auto failover audio focus to another healthy player if the current speaker stalled
                if (this.duelState.audioFocusId === streamId) {
                    this._ensureAudioFocus(true);
                }
                const copy = this._healthOverlayCopy(reason, false);
                this.roomClient.sendDuelNotice({
                    stage: 'STREAM_STALLED',
                    title: '推流画面或识分异常',
                    body: `${copy.title} · ${copy.sub}`,
                    targetStreamId: streamId,
                    roundNumber: this.duelState.roundNumber || 1,
                    alsoChat: false
                });
            } else if (status === 'OK' && reason === 'RECOVERED') {
                this.visionEngine?.visualSync?.removeStream(streamId);
                this.toast(`✅ ${existing.playerName} 画面已恢复，正在自动重新同步进度...`, 3000);
                if (this.streams.length >= 2 && this.duelState.phase === 'GAMEPLAY') {
                    this.autoSyncAttempt = 0;
                    this.autoSyncRefined = false;
                    this._scheduleAutoSyncAttempt(3200);
                }
            }
        }
    },

    _maybeEmitReadyToStartNotice() {
        if (!this.isActiveEngine || !this.roomClient) return;
        const n = this.streams.length;
        if (n < 2) {
            this.readyNoticeSentForCount = 0;
            return;
        }
        if (this.duelState.phase !== 'GAMEPLAY' || (this.duelState.song && this.duelState.song.title)) return;
        const anyBusy = this.streams.some(s => {
            const st = this.duelState.livePlayers[s.streamId]?.screenState;
            return st === 'PLAYING' || st === 'INTRO';
        });
        if (anyBusy || this.readyNoticeSentForCount === n) return;
        this.readyNoticeSentForCount = n;
        this.roomClient.sendDuelNotice({
            stage: 'READY_TO_START',
            title: `选手已就位 (${n}人)`,
            body: '现在可以选择同一首歌曲进入游戏开始对决！',
            roundNumber: this.duelState.roundNumber || 1,
            alsoChat: true
        });
    },

    playStageChime(stage) {
        if (this.mode === 'obs') return;
        try {
            const ctx = this.audioEngine?.ctx;
            if (!ctx || ctx.state !== 'running') return;
            const now = ctx.currentTime;
            const notes = stage === 'RESULTS_READY' ? [523.25, 659.25, 783.99]
                : (stage === 'NEXT_ROUND_READY' ? [587.33, 880.0]
                    : (stage === 'STREAM_STALLED' ? [329.63, 261.63] : [440.0, 554.37]));
            notes.forEach((freq, idx) => {
                const osc = ctx.createOscillator();
                const gain = ctx.createGain();
                osc.type = 'sine';
                osc.frequency.setValueAtTime(freq, now + idx * 0.08);
                gain.gain.setValueAtTime(0.0001, now + idx * 0.08);
                gain.gain.exponentialRampToValueAtTime(0.08, now + idx * 0.08 + 0.02);
                gain.gain.exponentialRampToValueAtTime(0.0001, now + idx * 0.08 + 0.28);
                osc.connect(gain);
                gain.connect(ctx.destination);
                osc.start(now + idx * 0.08);
                osc.stop(now + idx * 0.08 + 0.30);
            });
        } catch (_) {}
    },

    showStageNotice(notice) {
        const el = document.getElementById('stageNoticePill');
        if (!el || !notice) return;
        const st = String(notice.stage || '').toUpperCase();
        const text = notice.title && notice.body
            ? `${notice.title} · ${notice.body}`
            : (notice.title || notice.body || '');
        if (!text) return;
        el.textContent = text;
        el.className = 'stage-notice-pill visible' +
            (st === 'RESULTS_READY' || st === 'PLAYER_SETTLED' ? ' stage-results'
                : (st === 'NEXT_ROUND_READY' || st === 'READY_TO_START' ? ' stage-next'
                    : (st === 'STREAM_STALLED' ? ' stage-warn' : '')));
        this.playStageChime(st);
        if (this.stageNoticeTimer) clearTimeout(this.stageNoticeTimer);
        this.stageNoticeTimer = setTimeout(() => {
            el.classList.remove('visible');
        }, 5500);
    },

    handleSongDetected(song, playerName, streamId = '') {
        const isResultBackfill = song.source === 'RESULT_BACKFILL';
        const isDiffOnly = Boolean(song.diffOnly);

        // Update THIS player's personal difficulty/level immediately (supports >2 players on different diffs!)
        if (streamId && song.difficulty) {
            const stInfo = this.streams.find(s => s.streamId === streamId);
            const curLp = (this.duelState.livePlayers || {})[streamId] || {
                streamId,
                playerName: stInfo ? stInfo.publisherName : playerName,
                rate: 101.0,
                deltaFrom101: 0,
                delayMs: (this.duelState.streamDelaysMs || {})[streamId] || 0
            };
            curLp.difficulty = song.difficulty;
            curLp.level = song.level || (this.duelState.song?.levels?.[song.difficulty]) || '';
            curLp.chartType = song.chartType || curLp.chartType || this.duelState.song?.chartType || '';
            curLp.updatedAtMs = Date.now();
            this.duelState.livePlayers[streamId] = curLp;
            if (this.duelState.results && this.duelState.results[streamId]) {
                this.duelState.results[streamId].difficulty = curLp.difficulty;
                this.duelState.results[streamId].level = curLp.level;
            }
            if (this.isActiveEngine && this.roomClient) {
                this.dirtyLiveStreams.add(streamId);
                this._scheduleLiveScoreFlush();
            }
            this.renderGrid();
            this.renderSongBanner();
            if (this.duelState.phase === 'RESULTS') this.renderResultsBoard();
        }

        // Diff-only detections never replace the locked song metadata or reset rounds!
        if (isDiffOnly) {
            return;
        }

        const info = {
            chartId: song.chartId,
            chartType: song.chartType,
            title: song.title,
            artist: song.artist,
            difficulty: song.difficulty,
            level: song.level,
            levels: song.levels ? { ...song.levels } : {},
            charters: song.charters ? { ...song.charters } : {},
            charter: song.charter,
            bpm: song.bpm,
            coverUrl: song.coverUrl,
            detectedBy: isResultBackfill
                ? (song.fromCatalog ? `结算曲库校准 (${playerName})` : `结算页识别 (${playerName})`)
                : (song.source === 'OFFICIAL_CATALOG' ? `谱面库匹配 (${playerName})` : `加载页捕获 (${playerName})`),
            updatedAtMs: Date.now()
        };

        // Settlement-header backfill ONLY enriches song metadata — NEVER wipes results or leaves RESULTS phase!
        if (isResultBackfill) {
            const cur = this.duelState.song;
            const curIsOfficial = Boolean(cur && cur.title && cur.chartType && cur.chartType !== 'CUSTOM' && !String(cur.chartId || '').startsWith('CUSTOM'));
            // If we already locked the exact same official chart during Intro, only fill missing levels/charters
            if (curIsOfficial && (!song.fromCatalog || cur.chartId === info.chartId)) {
                if (song.fromCatalog && cur.chartId === info.chartId && (!cur.levels || Object.keys(cur.levels).length === 0)) {
                    this.duelState.song = { ...cur, levels: info.levels, charters: info.charters };
                    this.renderSongBanner();
                    if (this.duelState.phase === 'RESULTS') this.renderResultsBoard();
                    if (this.roomClient) this.roomClient.sendDuelUpdate({ song: this.duelState.song });
                }
                return;
            }
            // Upgrade empty, custom, or mis-matched intro song with verified official Settlement Header match!
            if (!cur || !cur.title || !curIsOfficial || song.fromCatalog) {
                this.currentSongMeta = {
                    fromCatalog: Boolean(song.fromCatalog),
                    distance: typeof song.distance === 'number' ? song.distance : (song.fromCatalog ? 0.06 : 0.5),
                    chartId: info.chartId
                };
                this.duelState.song = info;
                this.renderSongBanner();
                if (this.duelState.phase === 'RESULTS') this.renderResultsBoard();
                this.toast(`🎵 结算校准曲目：${info.title}`, 3200);
                if (this.roomClient) {
                    this.roomClient.sendDuelUpdate({ song: info });
                }
            }
            return;
        }

        // Guard: if any player is currently sitting on the Settlement Screen waiting for teammates to finish,
        // do NOT wipe freshly captured results due to a stray/early intro card on another stream!
        const anyInResultNow = this.streams.some(s => (this.duelState.livePlayers[s.streamId]?.screenState === 'RESULT'));
        const existingResultCount = Object.keys(this.duelState.results || {}).length;
        const latestResTs = existingResultCount > 0
            ? Math.max(...Object.values(this.duelState.results).map(r => Number(r.updatedAtMs || 0)))
            : 0;
        const allSettled = this.streams.length > 0 && existingResultCount >= this.streams.length;

        const shouldStartNewRound = this.duelState.phase === 'RESULTS'
            || (existingResultCount > 0 && !anyInResultNow && (allSettled || (Date.now() - latestResTs > 15000)));

        // Multi-player redundancy confidence upgrade within the SAME round:
        // If another player already recognized a song this round, only replace it when the new match
        // has strictly higher confidence (OFFICIAL_CATALOG > CUSTOM, or distance improves by > 0.025).
        if (!shouldStartNewRound && this.duelState.song && this.duelState.song.title) {
            const curIsOfficial = Boolean(
                this.duelState.song.chartType &&
                this.duelState.song.chartType !== 'CUSTOM' &&
                !String(this.duelState.song.chartId || '').startsWith('CUSTOM')
            );
            const newIsOfficial = Boolean(song.fromCatalog);
            const prevDist = typeof this.currentSongMeta?.distance === 'number' ? this.currentSongMeta.distance : 0.5;
            const newDist = typeof song.distance === 'number' ? song.distance : 0.5;
            const shouldUpgrade = (!curIsOfficial && newIsOfficial) ||
                (curIsOfficial && newIsOfficial && (newDist + 0.025 < prevDist));
            if (!shouldUpgrade) {
                return;
            }
        }

        if (shouldStartNewRound) {
            this._clearAutoTimers();
            this._clearAllGhostStreams();
            if (this.duelState.phase === 'RESULTS') {
                this.duelState.roundNumber = (this.duelState.roundNumber || 1) + 1;
            }
            this.duelState.results = {};
            this.duelState.livePlayers = {};
            this.duelState.resultsUntilMs = 0;
            this.duelState.streamDelaysMs = {};
            this.streamHealthReasons.clear();
            this.autoSyncRound = 0;
            this.autoSyncPlayerCount = 0;
            this.autoSyncAttempt = 0;
            this.autoSyncRefined = false;
            this.visionEngine.resetRound({ requireLeaveResult: false });
            if (streamId && song.difficulty) {
                this.duelState.livePlayers[streamId] = {
                    streamId,
                    playerName,
                    rate: 101.0,
                    deltaFrom101: 0,
                    delayMs: 0,
                    difficulty: song.difficulty,
                    level: song.level || '',
                    chartType: song.chartType || '',
                    screenState: 'INTRO',
                    updatedAtMs: Date.now()
                };
            }
        }

        this.currentSongMeta = {
            fromCatalog: Boolean(song.fromCatalog),
            distance: typeof song.distance === 'number' ? song.distance : (song.fromCatalog ? 0.08 : 0.5),
            chartId: info.chartId
        };
        this.duelState.song = info;
        if (shouldStartNewRound || this.duelState.phase !== 'RESULTS') {
            this.duelState.phase = 'GAMEPLAY';
        }
        this.renderAll();
        this.toast(`🎵 已锁定曲目：${info.title} [${info.difficulty} ${info.level}]`, 3600);
        if (this.roomClient) {
            if (shouldStartNewRound) {
                const zeroed = {};
                for (const s of this.streams) zeroed[s.streamId] = 0;
                if (Object.keys(zeroed).length > 0) this.roomClient.sendSyncDelays(zeroed);
            }
            this.roomClient.sendDuelUpdate({
                song: info,
                phase: this.duelState.phase,
                resultsUntilMs: shouldStartNewRound ? 0 : (this.duelState.resultsUntilMs || 0),
                clearResults: shouldStartNewRound,
                clearLivePlayers: shouldStartNewRound,
                livePlayers: (streamId && this.duelState.livePlayers[streamId]) ? { [streamId]: this.duelState.livePlayers[streamId] } : undefined
            });
        }
    },

    handleScreenState(streamId, state, playStartMs) {
        const st = this.streams.find(s => s.streamId === streamId);
        const existing = (this.duelState.livePlayers || {})[streamId] || {
            streamId,
            playerName: st ? st.publisherName : streamId,
            rate: 101.0,
            deltaFrom101: 0,
            delayMs: (this.duelState.streamDelaysMs || {})[streamId] || 0
        };
        existing.screenState = state;
        if (playStartMs) existing.playStartMs = playStartMs;
        existing.updatedAtMs = Date.now();
        this.duelState.livePlayers[streamId] = existing;
        this.renderGrid();

        if (this.isActiveEngine && this.roomClient && (state === 'INTRO' || state === 'RESULT')) {
            this.dirtyLiveStreams.add(streamId);
            this._scheduleLiveScoreFlush();
        }

        // Automatically run (and re-run as 3rd/4th player enters!) multi-tier sync once >=2 players are PLAYING!
        if (state === 'PLAYING' && this.isActiveEngine && this.streams.length >= 2) {
            const playingCount = this.streams.filter(s => (this.duelState.livePlayers[s.streamId]?.screenState === 'PLAYING')).length;
            const newRoundTrigger = this.autoSyncRound !== this.duelState.roundNumber;
            const morePlayersJoined = playingCount > this.autoSyncPlayerCount;
            if (playingCount >= 2 && (newRoundTrigger || morePlayersJoined)) {
                this.autoSyncRound = this.duelState.roundNumber;
                this.autoSyncPlayerCount = playingCount;
                this.autoSyncAttempt = 0;
                this.autoSyncRefined = false;
                this._scheduleAutoSyncAttempt(newRoundTrigger ? 4600 : 2800);
            }
        }
    },

    _scheduleAutoSyncAttempt(delayMs) {
        if (this.autoSyncTimer) { clearTimeout(this.autoSyncTimer); this.autoSyncTimer = null; }
        this.autoSyncTimer = setTimeout(async () => {
            this.autoSyncTimer = null;
            if (!this.isActiveEngine || this.duelState.phase !== 'GAMEPLAY' || this.streams.length < 2) return;
            this.autoSyncAttempt++;
            const ok = await this.runAutoSync(true);
            if (ok) {
                // Schedule one fine refinement pass 4.5s after initial sync settles!
                if (!this.autoSyncRefined) {
                    this.autoSyncRefined = true;
                    this._scheduleAutoSyncAttempt(4500);
                }
            } else if (this.autoSyncAttempt < 6) {
                // Retry automatically once denser notes appear on the playfield
                this._scheduleAutoSyncAttempt(3200);
            }
        }, delayMs);
    },

    _clearAutoTimers() {
        if (this.autoSyncTimer) { clearTimeout(this.autoSyncTimer); this.autoSyncTimer = null; }
        if (this.resultsAutoReturnTimer) { clearTimeout(this.resultsAutoReturnTimer); this.resultsAutoReturnTimer = null; }
        if (this.partialResultFallbackTimer) { clearTimeout(this.partialResultFallbackTimer); this.partialResultFallbackTimer = null; }
    },

    handleLiveScore(streamId, playerName, info) {
        const existing = (this.duelState.livePlayers || {})[streamId] || {};
        this.duelState.livePlayers[streamId] = {
            ...existing,
            streamId,
            playerName,
            rate: info.rate,
            deltaFrom101: info.deltaFrom101,
            delayMs: (this.duelState.streamDelaysMs || {})[streamId] || 0,
            screenState: 'PLAYING',
            playStartMs: info.playStartMs || existing.playStartMs || 0,
            updatedAtMs: Date.now()
        };
        this.renderGrid();

        if (this.roomClient) {
            this.dirtyLiveStreams.add(streamId);
            this._scheduleLiveScoreFlush();
        }
    },

    _scheduleLiveScoreFlush() {
        const now = Date.now();
        const elapsed = now - this.lastLivePushTs;
        if (elapsed >= 120) {
            this._flushLiveScores();
            return;
        }
        if (!this.livePushTimer) {
            this.livePushTimer = setTimeout(() => {
                this.livePushTimer = null;
                this._flushLiveScores();
            }, Math.max(20, 120 - elapsed));
        }
    },

    _flushLiveScores() {
        if (!this.roomClient || this.dirtyLiveStreams.size === 0) return;
        const deltaPayload = {};
        for (const sid of this.dirtyLiveStreams) {
            if (this.duelState.livePlayers[sid]) {
                deltaPayload[sid] = this.duelState.livePlayers[sid];
            }
        }
        this.dirtyLiveStreams.clear();
        if (Object.keys(deltaPayload).length > 0) {
            this.lastLivePushTs = Date.now();
            this.roomClient.sendDuelUpdate({ livePlayers: deltaPayload });
        }
    },

    handleResultDetected(streamId, playerName, res) {
        const curLp = (this.duelState.livePlayers || {})[streamId];
        const entry = {
            streamId,
            playerName,
            difficulty: res.difficulty || curLp?.difficulty || '',
            level: res.level || curLp?.level || '',
            achievement: res.achievement,
            rank: res.rank,
            critical: res.critical,
            perfect: res.perfect,
            great: res.great,
            good: res.good,
            miss: res.miss,
            early: res.early,
            late: res.late,
            dxScore: res.dxScore,
            comboBadge: res.comboBadge,
            updatedAtMs: Date.now()
        };
        this.duelState.results[streamId] = entry;
        this.toast(`🏆 已捕获 ${playerName} 结算成绩：${entry.achievement.toFixed(4)}% (${entry.rank})`, 3600);

        const activeCount = this.streams.length;
        const doneCount = this.streams.filter(s => Boolean(this.duelState.results[s.streamId])).length;
        const updatePayload = { results: { [streamId]: entry } };

        if (activeCount > 0 && doneCount >= activeCount) {
            // ALL active players settled -> automatically display Final Ranking page for 5 seconds!
            this._enterAutoResultsShowcase(this.SHOWCASE_MS, updatePayload);
            return;
        }

        // Notify the individual settled player without interrupting players still playing
        if (this.isActiveEngine && this.roomClient) {
            this.roomClient.sendDuelNotice({
                stage: 'PLAYER_SETTLED',
                title: '已识别你的结算成绩',
                body: `${entry.achievement.toFixed(4)}% (${entry.rank}) · 等待其他选手完曲后公布最终排名`,
                targetStreamId: streamId,
                roundNumber: this.duelState.roundNumber || 1,
                alsoChat: false
            });
        }

        // Fallback safety: if another player quit mid-song, still display ranking after 12s
        if (this.isActiveEngine && activeCount > 1 && doneCount > 0 && !this.partialResultFallbackTimer) {
            this.partialResultFallbackTimer = setTimeout(() => {
                this.partialResultFallbackTimer = null;
                if (this.duelState.phase !== 'RESULTS' && Object.keys(this.duelState.results || {}).length > 0) {
                    this._enterAutoResultsShowcase(this.SHOWCASE_MS, {});
                }
            }, this.PARTIAL_FALLBACK_MS);
        }

        this.renderAll();
        if (this.roomClient) {
            this.roomClient.sendDuelUpdate(updatePayload);
        }
    },

    _enterAutoResultsShowcase(durationMs = 5000, extraPayload = {}) {
        if (this.partialResultFallbackTimer) {
            clearTimeout(this.partialResultFallbackTimer);
            this.partialResultFallbackTimer = null;
        }
        if (this.autoSyncTimer) {
            clearTimeout(this.autoSyncTimer);
            this.autoSyncTimer = null;
        }
        const untilMs = Date.now() + durationMs;
        this.duelState.phase = 'RESULTS';
        this.duelState.resultsUntilMs = untilMs;
        this.renderAll();
        this.toast(`🎉 全部选手结算完毕！自动展示最终排名 ${Math.round(durationMs / 1000)} 秒...`, 3500);

        if (this.roomClient) {
            this.roomClient.sendDuelUpdate({
                ...extraPayload,
                phase: 'RESULTS',
                resultsUntilMs: untilMs
            });

            if (this.isActiveEngine) {
                const roundNo = this.duelState.roundNumber || 1;
                const ranked = Object.values(this.duelState.results || {}).sort((a, b) => {
                    if (Math.abs((b.achievement || 0) - (a.achievement || 0)) > 1e-6) {
                        return (b.achievement || 0) - (a.achievement || 0);
                    }
                    return (b.dxScore || 0) - (a.dxScore || 0);
                });
                ranked.forEach((r, idx) => {
                    this.roomClient.sendDuelNotice({
                        noticeId: `res_r${roundNo}_${r.streamId}`,
                        stage: 'RESULTS_READY',
                        title: `第 ${roundNo} 曲已结算 · 排名 #${idx + 1}`,
                        body: `达成率 ${Number(r.achievement || 0).toFixed(4)}% (${r.rank}) · 请返回选曲页面等待下一首`,
                        targetStreamId: r.streamId,
                        roundNumber: roundNo,
                        alsoChat: false
                    });
                });
                const summary = ranked.map((r, i) => `#${i + 1} ${r.playerName} ${Number(r.achievement || 0).toFixed(4)}%`).join(' | ');
                // Record summary into room chat ONLY so players don't get double OS notifications!
                this.roomClient.sendDuelNotice({
                    noticeId: `res_sum_r${roundNo}`,
                    stage: 'RESULTS_READY',
                    title: `第 ${roundNo} 曲结算完毕`,
                    body: summary ? `${summary} · 5s 后进入下一局` : '5s 后返回舞台',
                    roundNumber: roundNo,
                    chatOnly: true,
                    alsoChat: true
                });
            }
        }

        if (this.resultsAutoReturnTimer) clearTimeout(this.resultsAutoReturnTimer);
        if (this.isActiveEngine) {
            this.resultsAutoReturnTimer = setTimeout(() => {
                this.resultsAutoReturnTimer = null;
                if (this.duelState.phase === 'RESULTS') {
                    this._finishResultsShowcaseAndPrepareNext();
                }
            }, durationMs);
        }
    },

    _finishResultsShowcaseAndPrepareNext() {
        this._clearAllGhostStreams();
        this.currentSongMeta = null;
        this.streamHealthReasons.clear();
        this.duelState.phase = 'GAMEPLAY';
        this.duelState.resultsUntilMs = 0;
        this.duelState.roundNumber = (this.duelState.roundNumber || 1) + 1;
        this.duelState.song = null;
        this.duelState.livePlayers = {};
        this.duelState.results = {};
        this.duelState.streamDelaysMs = {};
        this.autoSyncRound = 0;
        this.autoSyncAttempt = 0;
        this.autoSyncRefined = false;
        this.visionEngine.resetRound({ requireLeaveResult: true });
        this.renderAll();
        if (this.roomClient) {
            this.roomClient.sendDuelReset(true);
            if (this.isActiveEngine) {
                this.roomClient.sendDuelNotice({
                    stage: 'NEXT_ROUND_READY',
                    title: `Round #${this.duelState.roundNumber} 已就绪`,
                    body: '排名展示完毕，现在可以再开下一首歌曲！',
                    roundNumber: this.duelState.roundNumber,
                    alsoChat: true
                });
            }
        }
    },

    startResultsCountdownLoop() {
        if (this.resultsCountdownTimer) clearInterval(this.resultsCountdownTimer);
        this.resultsCountdownTimer = setInterval(() => {
            const pill = document.getElementById('resultsCountdownPill');
            const textEl = document.getElementById('resultsCountdownText');
            const fillEl = document.getElementById('resultsCountdownFill');
            if (!pill || !textEl || !fillEl) return;
            const until = Number(this.duelState.resultsUntilMs || 0);
            if (this.duelState.phase === 'RESULTS' && until > Date.now()) {
                const remMs = Math.max(0, until - Date.now());
                const secs = Math.ceil(remMs / 1000);
                const pct = Math.max(0, Math.min(100, (remMs / this.SHOWCASE_MS) * 100));
                pill.classList.remove('hidden');
                textEl.textContent = `${secs}s 后自动返回对决舞台`;
                fillEl.style.width = `${pct.toFixed(1)}%`;
            } else {
                pill.classList.add('hidden');
            }
        }, 200);
    },

    // ========================================================================
    // Dual-Core Auto Gameplay Sync:
    //   1) Audio Onset NCC (±10s) when >=2 streams carry active game audio
    //   2) Playfield Visual Note-Flux NCC (±10s, 0-audio, 180° flip/mirror invariant!)
    //      — works seamlessly for iOS/iPad ReplayKit & Android/Windows!
    // ========================================================================
    async runAutoSync(silent = false) {
        if (this.streams.length < 2) {
            if (!silent) this.toast('需要至少 2 位选手画面才能执行自动画面同步');
            return false;
        }
        if (this.syncInFlight) return false;
        this.syncInFlight = true;

        const btn = document.getElementById('btnAutoSync');
        const old = btn ? btn.textContent : '';
        if (btn) { btn.disabled = true; btn.textContent = '⚡ 正在分析音符与声纹时差...'; }

        try {
            const existing = { ...(this.duelState.streamDelaysMs || {}) };
            const activeIds = this.streams.map(s => s.streamId);

            // Core 1: Audio Onset NCC (only when >=2 audio tracks are active & AudioContext is running)
            if (this.audioEngine && this.audioEngine.tracks.size >= 2 && !this.audioEngine.isSuspended()) {
                const audioRes = await this.audioEngine.calibrateGameplaySync(existing, { maxSearchMs: 10000 });
                if (audioRes.ok && audioRes.confidence >= 0.34) {
                    this.applyStreamDelays(audioRes.delaysMs);
                    this.toast(`⚡ 声纹画面自动同步完成（置信度 ${Math.round(audioRes.confidence * 100)}%）`, 3800);
                    return true;
                }
            }

            // Core 2: Audio-Free Playfield Radial Note-Flux Visual NCC (supports iPad/iOS/Android/180° flip!)
            const visRes = this.visionEngine.calibrateVisualSync(activeIds, existing, { maxSearchMs: 10000 });
            if (visRes && visRes.ok) {
                this.applyStreamDelays(visRes.delaysMs);
                this.toast(`⚡ ${visRes.message}`, 4000);
                return true;
            }

            // Core 3: Cross-difficulty no-audio fallback via playStartMs (101.0% appearance timestamp)
            const diffSet = new Set(activeIds.map(id => this.duelState.livePlayers?.[id]?.difficulty).filter(Boolean));
            if (diffSet.size >= 2 || this.autoSyncAttempt >= 3) {
                const startRes = this.visionEngine.calibratePlayStartSync(activeIds, existing);
                if (startRes && startRes.ok) {
                    this.applyStreamDelays(startRes.delaysMs);
                    this.toast(`⚡ ${startRes.message}`, 4000);
                    return true;
                }
            }

            if (!silent) {
                this.toast(`⚠ ${(visRes && visRes.message) || '暂未检测到足够音符运动特征，请在游玩出音符后重试'}`, 4200);
            }
            return false;
        } finally {
            this.syncInFlight = false;
            if (btn) { btn.disabled = false; btn.textContent = old; }
        }
    },

    applyStreamDelays(delaysMs) {
        this.duelState.streamDelaysMs = { ...(this.duelState.streamDelaysMs || {}), ...delaysMs };
        this.renderHeader();
        this.renderGrid();
        if (this.roomClient) {
            this.roomClient.sendSyncDelays(this.duelState.streamDelaysMs);
        }
    },

    nudgeDelay(streamId, deltaMs) {
        const cur = Number((this.duelState.streamDelaysMs || {})[streamId] || 0);
        const next = Math.max(0, Math.min(12000, cur + deltaMs));
        this.applyStreamDelays({ [streamId]: next });
    },

    resetDelays() {
        const zeroed = {};
        for (const s of this.streams) zeroed[s.streamId] = 0;
        this.duelState.streamDelaysMs = zeroed;
        this.renderHeader();
        this.renderGrid();
        if (this.roomClient) this.roomClient.sendSyncDelays(zeroed);
        this.toast('↺ 已将所有选手画面延迟归零 (0ms)');
    },

    // ========================================================================
    // Minimal Controls & Collapsible Debug Modal Actions
    // ========================================================================
    openDebugModal() {
        document.getElementById('debugModal')?.classList.remove('hidden');
    },

    closeDebugModal() {
        document.getElementById('debugModal')?.classList.add('hidden');
    },

    toggleDebugMode() {
        this.debugMode = !this.debugMode;
        document.body.classList.toggle('debug-mode', this.debugMode);
        const btn = document.getElementById('btnToggleNudge');
        if (btn) btn.classList.toggle('active', this.debugMode);
        this.toast(this.debugMode ? '🎚 已在选手画面下方展开手动延迟微调条' : '已隐藏手动延迟微调条');
    },

    setPhase(phase) {
        this.duelState.phase = phase;
        if (phase === 'GAMEPLAY') {
            this.duelState.resultsUntilMs = 0;
            if (this.resultsAutoReturnTimer) {
                clearTimeout(this.resultsAutoReturnTimer);
                this.resultsAutoReturnTimer = null;
            }
        }
        this.renderAll();
        if (this.roomClient) this.roomClient.sendDuelUpdate({ phase, resultsUntilMs: this.duelState.resultsUntilMs || 0 });
    },

    focusAudio(streamId) {
        this.unlockAudio();
        this.duelState.audioFocusId = streamId;
        this.duelState.audioMode = 'SINGLE_FOCUS';
        this.audioEngine.updateConfig({ mode: 'SINGLE_FOCUS', focusStreamId: streamId });
        this.renderGrid();
        this.renderSongBanner();
        if (this.roomClient) {
            this.roomClient.sendDuelUpdate({ audioFocusId: streamId, audioMode: 'SINGLE_FOCUS' });
        }
    },

    startNewRound() {
        this._clearAutoTimers();
        this.duelState.roundNumber = (this.duelState.roundNumber || 1) + 1;
        this.duelState.phase = 'GAMEPLAY';
        this.duelState.resultsUntilMs = 0;
        this.duelState.livePlayers = {};
        this.duelState.results = {};
        this.duelState.streamDelaysMs = {};
        this.autoSyncRound = 0;
        this.autoSyncAttempt = 0;
        this.autoSyncRefined = false;
        this.visionEngine.resetRound();
        this.renderAll();
        if (this.roomClient) this.roomClient.sendDuelReset(false);
        this.toast(`✨ 已重置为 Round #${this.duelState.roundNumber}！`);
    },

    copyObsUrl() {
        const u = new URL(window.location.href);
        u.searchParams.set('mode', 'obs');
        u.searchParams.set('role', 'auto');
        u.searchParams.delete('mute');
        if (this.roomCode) u.searchParams.set('room', this.roomCode);
        const text = u.toString();
        navigator.clipboard?.writeText(text).then(
            () => this.toast('📋 已复制 OBS 舞台源地址（1920×1080，含画面+同步主音频，如需独立音频源请给舞台源加 &mute=1）！', 4800),
            () => prompt('复制以下 OBS 舞台源地址：', text)
        );
    },

    copyObsAudioUrl() {
        const u = new URL(window.location.href);
        u.searchParams.set('mode', 'audio');
        u.searchParams.set('role', 'viewer');
        u.searchParams.delete('mute');
        if (this.roomCode) u.searchParams.set('room', this.roomCode);
        const text = u.toString();
        navigator.clipboard?.writeText(text).then(
            () => this.toast('🔊 已复制 OBS 独立同步音频源（推荐 420×110，与舞台画面严格同步，可单独控制音量/混音器）！', 4800),
            () => prompt('复制以下 OBS 独立音频源地址：', text)
        );
    },

    // Official 1,513-Song Catalog Search Modal
    openCatalogModal() {
        document.getElementById('catalogModal').classList.remove('hidden');
        const inp = document.getElementById('catalogSearchInput');
        inp.value = '';
        this.renderCatalogResults('');
        setTimeout(() => inp.focus(), 50);
    },

    closeCatalogModal() {
        document.getElementById('catalogModal').classList.add('hidden');
    },

    renderCatalogResults(query) {
        const list = this.visionEngine.catalog.search(query, 30);
        const container = document.getElementById('catalogList');
        container.innerHTML = list.map(s => {
            const cov = s.hasCover ? `/api/duel/cover/${encodeURIComponent(s.id)}.jpg` : '';
            const diffs = Object.entries(s.levels || {}).filter(([d]) => d !== 'Basic');
            return `
            <div class="catalog-item">
                ${cov ? `<img class="catalog-thumb" src="${cov}" loading="lazy">` : `<div class="catalog-thumb"></div>`}
                <div class="catalog-info">
                    <div class="catalog-title">[${this._esc(s.chartType)}] ${this._esc(s.title)}</div>
                    <div class="catalog-sub">${this._esc(s.artist || '-')} · BPM ${this._esc(s.bpm || '-')}</div>
                </div>
                <div class="catalog-diffs">
                    ${diffs.map(([d, lv]) => {
                        const cls = d === 'Expert' ? 'd-exp' : (d === 'Re:Master' ? 'd-rem' : (d === 'Advanced' ? 'd-adv' : ''));
                        return `<button class="diff-pick-btn ${cls}" onclick="DuelStage.selectCatalogSong('${this._esc(s.id)}', '${this._esc(d)}')">${this._esc(d.replace('Re:Master', 'Re:M').replace('Master', 'MAS').replace('Expert', 'EXP').replace('Advanced', 'ADV'))} ${this._esc(lv)}</button>`;
                    }).join('')}
                </div>
            </div>`;
        }).join('');
    },

    selectCatalogSong(songId, difficulty) {
        const s = this.visionEngine.catalog.songs.find(x => x.id === songId);
        if (!s) return;
        const info = {
            chartId: s.id,
            chartType: s.chartType,
            title: s.title,
            artist: s.artist,
            difficulty,
            level: (s.levels && s.levels[difficulty]) || '',
            levels: s.levels ? { ...s.levels } : {},
            charters: s.charters ? { ...s.charters } : {},
            charter: (s.charters && s.charters[difficulty]) || '',
            bpm: s.bpm || '',
            coverUrl: s.hasCover ? `/api/duel/cover/${encodeURIComponent(s.id)}.jpg` : '',
            detectedBy: '房主手动锁定',
            updatedAtMs: Date.now()
        };
        this.duelState.song = info;
        this.closeCatalogModal();
        this.renderAll();
        if (this.roomClient) this.roomClient.sendDuelUpdate({ song: info });
        this.toast(`🎵 已锁定曲目：${info.title} [${info.difficulty} ${info.level}]`);
    },

    /** Upload ANY AstroDX Intro / Gameplay / Settlement screenshot to test & verify recognition live! */
    async handleTestImageUpload(inputEl) {
        const file = inputEl?.files?.[0];
        if (!file) return;
        inputEl.value = '';
        const url = URL.createObjectURL(file);
        const img = new Image();
        img.onload = async () => {
            try {
                this.toast('🧪 正在离线识别截图，请稍候...', 5000);
                const out = await this.visionEngine.analyzeSingleImage(img);
                window.__lastDuelTestResult = out;
                if (out.type === 'INTRO' && out.song) {
                    this.handleSongDetected(out.song, '截图测试');
                    this.toast(`✅ 识曲成功 (${out.elapsedMs}ms): [${out.song.chartType}] ${out.song.title} · ${out.song.difficulty} ${out.song.level} (${out.song.charter || '-'})`, 6000);
                } else if (out.type === 'RESULT' && out.result) {
                    const sid = 'test_' + Object.keys(this.duelState.results || {}).length;
                    const name = file.name.replace(/\.[^.]+$/, '') || '测试选手';
                    this.handleResultDetected(sid, name, out.result);
                    this.setPhase('RESULTS');
                    this.toast(`✅ 结算识别成功 (${out.elapsedMs}ms): ${out.result.achievement.toFixed(4)}% (${out.result.rank}) | Crit ${out.result.critical} Perf ${out.result.perfect} Grt ${out.result.great} Good ${out.result.good} Miss ${out.result.miss} | DX ${out.result.dxScore}`, 7000);
                } else if (out.type === 'PLAYING') {
                    const eng = out.engine ? ` · ${out.engine}` : '';
                    this.toast(`✅ 实时达成率识别 (${out.elapsedMs}ms${eng}): ${out.rate.toFixed(4)}% (置信度 ${out.confidence}%)`, 5000);
                } else {
                    this.toast(`⚠ 未检测到 AstroDX 曲目加载/游玩/结算特征 (${out.elapsedMs}ms)`, 4500);
                }
            } catch (e) {
                this.toast('❌ 识别出错: ' + e.message, 5000);
            } finally {
                URL.revokeObjectURL(url);
            }
        };
        img.src = url;
    },

    async unlockAudio() {
        await this.audioEngine.resume();
        this.refreshAudioUnlockBtn();
    },

    refreshAudioUnlockBtn() {
        const btn = document.getElementById('audioUnlockBtn');
        if (!btn) return;
        const show = this.mode !== 'obs' && this.mode !== 'audio' && this.audioEngine.tracks.size > 0 && this.audioEngine.isSuspended();
        btn.classList.toggle('hidden', !show);
    },

    startVuLoop() {
        const tick = () => {
            if (this.audioEngine && this.audioEngine.tracks.size > 0) {
                const lvls = this.audioEngine.getLevels();
                document.querySelectorAll('.vu-bars[data-vu]').forEach(el => {
                    const lv = lvls[el.dataset.vu] || 0;
                    const bars = el.querySelectorAll('.vu-bar');
                    bars.forEach((b, i) => {
                        const mult = [0.65, 1.0, 0.85, 0.5][i % 4];
                        b.style.height = Math.max(3, Math.round(lv * 12 * mult)) + 'px';
                    });
                });
                if (this.mode === 'audio') {
                    const focusId = this.audioEngine.getActiveFocusId();
                    const lv = focusId ? (lvls[focusId] || 0) : 0;
                    const aosBars = document.querySelectorAll('#aosVuBars i');
                    aosBars.forEach((b, i) => {
                        const mult = [0.45, 0.72, 1.0, 0.88, 0.96, 0.78, 0.62, 0.40][i % 8];
                        b.style.height = Math.max(5, Math.round(lv * 34 * mult)) + 'px';
                    });
                }
            }
            requestAnimationFrame(tick);
        };
        requestAnimationFrame(tick);
    },

    _esc(s) {
        return String(s ?? '').replace(/&/g, '&amp;').replace(/</g, '&lt;').replace(/>/g, '&gt;').replace(/"/g, '&quot;');
    }
};

window.DuelStage = DuelStage;
window.addEventListener('DOMContentLoaded', () => DuelStage.init());
