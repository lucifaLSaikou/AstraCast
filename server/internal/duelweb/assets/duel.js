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
        syncEnabled: true,
        streamDelaysMs: {},
        audioFocusId: '',
        audioMode: 'SINGLE_FOCUS',
        roundNumber: 1
    },

    visionEnabled: true,
    lastLivePushTs: 0,
    autoSyncedRound: 0,
    toastTimer: null,

    async init() {
        const params = new URLSearchParams(window.location.search);
        this.mode = (params.get('mode') || 'director').toLowerCase();
        this.role = (params.get('role') || (this.mode === 'obs' ? 'viewer' : 'host')).toLowerCase();
        this.roomCode = (params.get('room') || '').trim().toUpperCase();
        this.password = params.get('pass') || '';

        if (this.mode === 'obs') {
            document.body.classList.add('mode-obs');
        }

        this.fitScale();
        window.addEventListener('resize', () => this.fitScale());

        this.audioEngine = new AstraDuelRTC.DuelAudioSyncEngine();
        const unlock = () => this.audioEngine.resume().then(() => this.refreshAudioUnlockBtn());
        window.addEventListener('pointerdown', unlock, { passive: true });
        window.addEventListener('keydown', unlock, { passive: true });

        this.visionEngine = new AstraDuelVision.DuelVisionEngine({
            getStreams: () => this.collectStreamSources(),
            onSongDetected: (song, playerName) => this.handleSongDetected(song, playerName),
            onLiveScore: (sid, playerName, info) => this.handleLiveScore(sid, playerName, info),
            onResultDetected: (sid, playerName, res) => this.handleResultDetected(sid, playerName, res),
            onScreenState: (sid, state, playStartMs) => this.handleScreenState(sid, state, playStartMs),
            onStatus: (st, msg) => {
                const el = document.getElementById('dockStatus');
                if (el && (st === 'ready' || st === 'error')) el.textContent = `● ${msg}`;
            }
        });

        // Preload official 1,513-song catalog immediately!
        const count = await this.visionEngine.catalog.load('/api/duel/catalog');
        const cntSpan = document.getElementById('catalogCountSpan');
        if (cntSpan) cntSpan.textContent = String(count);

        if (!this.roomCode) {
            document.getElementById('dockStatus').textContent = '● 演示/测试模式（URL 传入 ?room=房间码 即可实时接入）';
            document.getElementById('hdrRoomCode').textContent = 'DEMO';
        } else {
            document.getElementById('hdrRoomCode').textContent = this.roomCode;
            this.connectRoom();
        }

        if (this.role === 'host' && this.visionEnabled) {
            this.visionEngine.start().catch(() => {});
        }

        this.startVuLoop();
        if (this.mode === 'obs') {
            this.audioEngine.resume().catch(() => {});
        } else {
            this.refreshAudioUnlockBtn();
        }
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
            displayName: this.role === 'host' ? 'AstroDX 导播渲染引擎' : 'AstroDX 观战端',
            platform: 'web',
            synced: true, // Always subscribe to Go SFU synchronized delay-buffered tracks!
            onStatus: (st, msg) => {
                document.getElementById('dockStatus').textContent = `● ${msg}`;
                if (st === 'connected' && this.role === 'host') {
                    this.roomClient.sendDuelUpdate({ hostRendererOn: true });
                }
            },
            onRoomState: (snap) => {
                this.roomSnapshot = snap;
                this.streams = snap.streams || [];
                document.getElementById('hdrRoomName').textContent = snap.roomName || 'AstroDX 对决房';
                document.getElementById('hdrRoomCode').textContent = snap.roomCode || this.roomCode;
                this.renderAll();
            },
            onDuelState: (state) => {
                this.mergeRemoteDuelState(state);
                this.renderAll();
            },
            onStreamMedia: (streamInfo, mediaStream) => {
                this.mediaStreams.set(streamInfo.streamId, mediaStream);
                if (mediaStream.getAudioTracks().length > 0) {
                    this.audioEngine.attachStream(streamInfo.streamId, mediaStream);
                    this.refreshAudioUnlockBtn();
                }
                this.renderGrid();
            },
            onStreamRemoved: (streamId) => {
                this.mediaStreams.delete(streamId);
                this.audioEngine.detachStream(streamId);
                this.renderGrid();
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
            this.visionEngine.resetRound();
            this.autoSyncedRound = 0;
        }
        this.audioEngine.updateConfig({
            mode: this.duelState.audioMode || 'SINGLE_FOCUS',
            focusStreamId: this.duelState.audioFocusId || null
        });
    },

    // ========================================================================
    // Rendering: Header, Dynamic 1v1v1... Grid, Per-Player Score Bars, Song & Results
    // ========================================================================
    renderAll() {
        this.renderHeader();
        this.renderSceneVisibility();
        this.renderGrid();
        this.renderSongBanner();
        this.renderResultsBoard();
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

        document.getElementById('btnScenePlay').classList.toggle('active', !isRes);
        document.getElementById('btnSceneResults').classList.toggle('active', isRes);
    },

    renderSceneVisibility() {
        const isRes = (this.duelState.phase || 'GAMEPLAY') === 'RESULTS';
        document.getElementById('sceneGameplay').classList.toggle('hidden', isRes);
        document.getElementById('sceneResults').classList.toggle('hidden', !isRes);
    },

    renderGrid() {
        const grid = document.getElementById('duelGrid');
        const n = this.streams.length;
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
        const activeIds = new Set(this.streams.map(s => s.streamId));
        for (const [sid, el] of this.cardEls.entries()) {
            if (!activeIds.has(sid)) {
                el.remove();
                this.cardEls.delete(sid);
            }
        }

        // Compute live ranking across all active players (individual, no teams!)
        const ranked = this.streams.map(st => {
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
        this.streams.forEach((st, idx) => {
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

            // Bind WebRTC media stream
            const videoEl = card.querySelector('.pov-video');
            const ms = this.mediaStreams.get(sid);
            if (ms && ms.getVideoTracks().length > 0 && videoEl.srcObject !== ms) {
                videoEl.srcObject = ms;
                videoEl.play().catch(() => {});
            }

            // Update score, rank & per-player score bar directly beneath this player's window!
            const lp = (this.duelState.livePlayers || {})[sid] || null;
            const res = (this.duelState.results || {})[sid] || null;
            const rate = res ? Number(res.achievement) : (lp && lp.rate > 0 ? Number(lp.rate) : null);
            const rank = rankMap.get(sid) || 0;
            const isLeader = rank === 1 && rate !== null;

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

            // Audio chip
            const hasAudio = !!(ms && ms.getAudioTracks().length > 0);
            const isFocus = this.audioEngine.config.mode === 'MIX_SYNC'
                ? hasAudio
                : (this.audioEngine.config.focusStreamId
                    ? this.audioEngine.config.focusStreamId === sid
                    : idx === 0);
            const audioChip = card.querySelector('.audio-chip');
            if (hasAudio && isFocus) {
                audioChip.className = 'mini-chip audio-chip audio-on';
                audioChip.innerHTML = `🔊 音频 <span class="vu-bars" data-vu="${sid}"><i class="vu-bar"></i><i class="vu-bar"></i><i class="vu-bar"></i><i class="vu-bar"></i></span>`;
            } else if (hasAudio) {
                audioChip.className = 'mini-chip audio-chip';
                audioChip.textContent = '🔈 点画面切音';
            } else {
                audioChip.className = 'mini-chip audio-chip hidden';
            }
        });
    },

    renderSongBanner() {
        const song = this.duelState.song;
        const img = document.getElementById('npJacketImg');
        const ph = document.getElementById('npJacketPlaceholder');
        const blur = document.getElementById('npBgBlur');
        const typePill = document.getElementById('npTypePill');
        const diffPill = document.getElementById('npDiffPill');

        if (!song || !song.title) {
            document.getElementById('npTitle').textContent = '等待选手进入歌曲加载界面（自动识曲）...';
            document.getElementById('npArtist').textContent = '-';
            document.getElementById('npCharter').textContent = '-';
            document.getElementById('npBpm').textContent = '-';
            document.getElementById('npSource').textContent = '自动识曲待命';
            img.classList.add('hidden');
            ph.classList.remove('hidden');
            typePill.classList.add('hidden');
            diffPill.classList.add('hidden');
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

        if (song.difficulty || song.level) {
            diffPill.textContent = `${song.difficulty || 'Master'} ${song.level || ''}`.trim();
            diffPill.className = 'np-diff-pill ' + this._diffClass(song.difficulty);
        } else {
            diffPill.classList.add('hidden');
        }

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

        document.getElementById('npAudioMode').textContent = this.duelState.audioMode === 'MIX_SYNC' ? '多路同步混音' : '单主声道';
    },

    renderResultsBoard() {
        const song = this.duelState.song;
        const heroJacket = document.getElementById('resHeroJacket');
        const heroBg = document.getElementById('resHeroBg');
        const heroDiff = document.getElementById('resHeroDiff');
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
            if (song.difficulty || song.level) {
                heroDiff.textContent = `${song.difficulty || 'Master'} ${song.level || ''}`.trim();
                heroDiff.className = 'np-diff-pill ' + this._diffClass(song.difficulty);
            } else {
                heroDiff.classList.add('hidden');
            }
        } else {
            document.getElementById('resHeroTitle').textContent = 'AstroDX 个人对决最终结算排名';
            document.getElementById('resHeroSub').textContent = '按最终达成率与 DX Score 自动排序';
            heroJacket.classList.add('hidden');
            heroDiff.classList.add('hidden');
        }

        const board = document.getElementById('resultsBoard');
        const entries = Object.values(this.duelState.results || {}).sort((a, b) => {
            if (Math.abs((b.achievement || 0) - (a.achievement || 0)) > 1e-6) {
                return (b.achievement || 0) - (a.achievement || 0);
            }
            return (b.dxScore || 0) - (a.dxScore || 0);
        });

        if (entries.length === 0) {
            board.innerHTML = `
                <div class="empty-arena">
                    <div class="empty-arena-icon">🏆</div>
                    <h2>等待识别玩家结算页面...</h2>
                    <p>当玩家完成游玩进入 AstroDX 结算页面时，AI 视觉引擎将自动抓取最终达成率、Rank、Critical / Perfect / Great / Good / Miss、Early / Late 与 DX Score，并在此生成最终排名！你也可以点击底部「🧪 截图测试」上传结算图体验。</p>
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
            return `
            <div class="result-row ${rankCls}">
                <div class="res-rank-col">
                    ${rank === 1 ? '<div class="res-crown">👑</div>' : ''}
                    <div class="res-rank-num">#${rank}</div>
                </div>
                <div class="res-player-col">
                    <div class="res-player-name">${this._esc(r.playerName || '选手')}</div>
                    <div class="res-badges-row">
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

    handleSongDetected(song, playerName) {
        const info = {
            chartId: song.chartId,
            chartType: song.chartType,
            title: song.title,
            artist: song.artist,
            difficulty: song.difficulty,
            level: song.level,
            charter: song.charter,
            bpm: song.bpm,
            coverUrl: song.coverUrl,
            detectedBy: song.source === 'OFFICIAL_CATALOG' ? `官方库匹配 (${playerName})` : `画面捕获 (${playerName})`,
            updatedAtMs: Date.now()
        };
        this.duelState.song = info;
        this.duelState.phase = 'GAMEPLAY';
        this.renderAll();
        this.toast(`🎵 自动识别曲目：${info.title} [${info.difficulty} ${info.level}]`, 3600);
        if (this.roomClient) {
            this.roomClient.sendDuelUpdate({ song: info, phase: 'GAMEPLAY' });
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

        // Auto-trigger gameplay sync ~2.8s after all players enter PLAYING in a new round!
        if (state === 'PLAYING' && this.role === 'host' && this.streams.length >= 2 && this.autoSyncedRound !== this.duelState.roundNumber) {
            const playingCount = this.streams.filter(s => (this.duelState.livePlayers[s.streamId]?.screenState === 'PLAYING')).length;
            if (playingCount >= 2 && playingCount === this.streams.length) {
                this.autoSyncedRound = this.duelState.roundNumber;
                setTimeout(() => {
                    if (this.duelState.phase === 'GAMEPLAY') this.runAutoSync(true);
                }, 2800);
            }
        }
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

        const now = Date.now();
        if (this.roomClient && now - this.lastLivePushTs >= 650) {
            this.lastLivePushTs = now;
            this.roomClient.sendDuelUpdate({ livePlayers: this.duelState.livePlayers });
        }
    },

    handleResultDetected(streamId, playerName, res) {
        const entry = {
            streamId,
            playerName,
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

        // If all active players have reached settlement, auto-transition to Final Ranking screen!
        const activeCount = this.streams.length;
        const doneCount = this.streams.filter(s => Boolean(this.duelState.results[s.streamId])).length;
        const updatePayload = { results: { [streamId]: entry } };
        if (activeCount > 0 && doneCount >= activeCount) {
            this.duelState.phase = 'RESULTS';
            updatePayload.phase = 'RESULTS';
            this.toast('🎉 全部选手结算完毕，已自动切换至最终排名画面！', 4000);
        }
        this.renderAll();
        if (this.roomClient) {
            this.roomClient.sendDuelUpdate(updatePayload);
        }
    },

    // ========================================================================
    // Dual-Engine Gameplay Sync (Audio Onset NCC ±10s + Visual Transition Fallback)
    // ========================================================================
    async runAutoSync(silent = false) {
        if (this.streams.length < 2) {
            if (!silent) this.toast('需要至少 2 位选手画面才能执行自动画面同步');
            return;
        }
        const btn = document.getElementById('btnAutoSync');
        const old = btn ? btn.textContent : '';
        if (btn) { btn.disabled = true; btn.textContent = '⚡ 正在分析音画时差...'; }

        try {
            const existing = { ...(this.duelState.streamDelaysMs || {}) };
            // 1. Primary: Wide-window ±10s Spectral Onset Cross-Correlation
            const audioRes = await this.audioEngine.calibrateGameplaySync(existing, { maxSearchMs: 10000 });
            if (audioRes.ok) {
                this.applyStreamDelays(audioRes.delaysMs);
                this.toast(`⚡ 声纹画面同步完成！置信度 ${Math.round(audioRes.confidence * 100)}%（已同步推送到 SFU 与所有观战端）`, 4200);
                return;
            }

            // 2. Fallback: Visual Intro -> Playfield Start Timestamp Sync (works even without game audio!)
            const startMap = this.visionEngine.getPlayStartMap();
            const activeWithStart = this.streams.filter(s => startMap[s.streamId] > 0);
            if (activeWithStart.length >= 2) {
                const rawVirtualStarts = {};
                for (const s of activeWithStart) {
                    // Compensate for already-applied SFU delay
                    rawVirtualStarts[s.streamId] = startMap[s.streamId] - Number(existing[s.streamId] || 0);
                }
                const latestStart = Math.max(...Object.values(rawVirtualStarts));
                const delaysMs = {};
                for (const s of activeWithStart) {
                    delaysMs[s.streamId] = Math.max(0, Math.min(11500, Math.round((latestStart - rawVirtualStarts[s.streamId]) / 20) * 20));
                }
                this.applyStreamDelays(delaysMs);
                this.toast('⚡ 已通过开曲画面切换时间差完成视频同步！', 4000);
                return;
            }

            if (!silent) {
                this.toast(`⚠ ${audioRes.message || '暂未检测到足够音画同步特征，可手动微调下方延迟按钮'}`, 4500);
            }
        } finally {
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
    // Host Toolbar Actions (Phase, Vision Toggle, Catalog Search, Demo Test, Reset)
    // ========================================================================
    setPhase(phase) {
        this.duelState.phase = phase;
        this.renderAll();
        if (this.roomClient) this.roomClient.sendDuelUpdate({ phase });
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

    async toggleVision() {
        this.visionEnabled = !this.visionEnabled;
        const btn = document.getElementById('btnToggleVision');
        if (this.visionEnabled) {
            btn.classList.add('active');
            btn.textContent = '🤖 AI识曲/识分/结算: 开';
            await this.visionEngine.start();
        } else {
            btn.classList.remove('active');
            btn.textContent = '🤖 AI识曲/识分/结算: 关';
            this.visionEngine.stop();
        }
    },

    startNewRound() {
        this.duelState.roundNumber = (this.duelState.roundNumber || 1) + 1;
        this.duelState.phase = 'GAMEPLAY';
        this.duelState.livePlayers = {};
        this.duelState.results = {};
        this.duelState.streamDelaysMs = {};
        this.autoSyncedRound = 0;
        this.visionEngine.resetRound();
        this.renderAll();
        if (this.roomClient) this.roomClient.sendDuelReset(false);
        this.toast(`✨ 已开启 Round #${this.duelState.roundNumber}，成绩与延迟已清零！`);
    },

    copyObsUrl() {
        const u = new URL(window.location.href);
        u.searchParams.set('mode', 'obs');
        u.searchParams.set('role', 'viewer');
        if (this.roomCode) u.searchParams.set('room', this.roomCode);
        const text = u.toString();
        navigator.clipboard?.writeText(text).then(
            () => this.toast('📋 已复制纯净 OBS 浏览器源地址（1920×1080）！'),
            () => prompt('复制以下 OBS 浏览器源地址：', text)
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
                    this.toast(`✅ 实时达成率识别 (${out.elapsedMs}ms): ${out.rate.toFixed(4)}% (置信度 ${out.confidence}%)`, 5000);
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
        const show = this.mode !== 'obs' && this.audioEngine.tracks.size > 0 && this.audioEngine.isSuspended();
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
