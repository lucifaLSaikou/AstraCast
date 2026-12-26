// ============================================================================
// AstraCast Duel WebRTC Multi-Stream Client + Rolling ±10s Spectral Onset Auto-Sync
// Subscribes to Go SFU synchronized delay-buffered tracks (`synced: true`) so
// video AND audio stay locked in smooth 60fps across Flutter, Web, and OBS!
// ============================================================================

(function (global) {
    'use strict';

    function randId(prefix = 'r') {
        return prefix + '_' + Math.random().toString(36).slice(2, 9);
    }

    function toRtcConfig(iceServers) {
        const list = Array.isArray(iceServers) && iceServers.length > 0
            ? iceServers.map(s => {
                const e = { urls: s.urls };
                if (s.username) e.username = s.username;
                if (s.credential) e.credential = s.credential;
                return e;
            })
            : [{ urls: ['stun:stun.l.google.com:19302', 'stun:stun1.l.google.com:19302'] }];
        return { iceServers: list, bundlePolicy: 'max-bundle', rtcpMuxPolicy: 'require' };
    }

    // ========================================================================
    // 1. DuelAudioSyncEngine: Native <audio> Playback (OBS CEF safe!) +
    //    Rolling 14s Spectral Onset Flux & ±10s Audio Cross-Correlation Sync
    // ========================================================================
    class DuelAudioSyncEngine {
        constructor() {
            this.ctx = null;
            this.tracks = new Map(); // streamId -> { audioTrackId, playEl, source, analyser, sinkGain, freqBuf, prevSpec, timeBuf, onsetRing, ringIdx, ringCount, rmsLevel, blocked }
            this.sampleTimer = null;
            this.stepMs = 10; // 100Hz onset sampling
            this.ringSize = 1400; // 14 seconds rolling history
            this.audioBlocked = false;
            this.config = {
                mode: 'SINGLE_FOCUS', // SINGLE_FOCUS | MIX_SYNC
                focusStreamId: null,
                masterVolume: 1.0,
                muted: false
            };
        }

        ensureContext() {
            if (!this.ctx) {
                const AC = global.AudioContext || global.webkitAudioContext;
                if (!AC) return null;
                this.ctx = new AC({ latencyHint: 'interactive', sampleRate: 48000 });
                this._startSamplingLoop();
            }
            return this.ctx;
        }

        async resume() {
            const ctx = this.ensureContext();
            if (ctx && ctx.state === 'suspended') {
                try { await ctx.resume(); } catch (_) {}
            }
            let blocked = false;
            for (const entry of this.tracks.values()) {
                if (entry.playEl && entry.playEl.paused) {
                    try {
                        await entry.playEl.play();
                        entry.blocked = false;
                    } catch (_) {
                        entry.blocked = true;
                        blocked = true;
                    }
                }
            }
            this.audioBlocked = blocked;
            this.applyRouting();
            return ctx ? ctx.state : 'unavailable';
        }

        isSuspended() {
            return this.audioBlocked || !this.ctx || this.ctx.state !== 'running';
        }

        isAudioBlocked() {
            return this.audioBlocked;
        }

        hasAnyPlayableAudio() {
            return this.tracks.size > 0;
        }

        getActiveFocusId() {
            if (this.tracks.size === 0) return null;
            if (this.config.mode === 'SINGLE_FOCUS') {
                if (this.config.focusStreamId && this.tracks.has(this.config.focusStreamId)) {
                    return this.config.focusStreamId;
                }
                return this.tracks.keys().next().value || null;
            }
            return this.config.focusStreamId || this.tracks.keys().next().value || null;
        }

        attachStream(streamId, mediaStream) {
            if (!mediaStream) return;
            const audioTracks = mediaStream.getAudioTracks();
            if (!audioTracks || audioTracks.length === 0) return;

            const existing = this.tracks.get(streamId);
            if (existing && existing.audioTrackId === audioTracks[0].id) return;
            if (existing) this.detachStream(streamId);

            // Native <audio> element drives actual speaker/OBS CEF output (bypasses crbug.com/933677
            // and preserves browser WebRTC native lip-sync with the delayed <video> track!).
            const audioOnly = new MediaStream([audioTracks[0]]);
            const playEl = document.createElement('audio');
            playEl.autoplay = true;
            playEl.playsInline = true;
            playEl.muted = true; // unmuted selectively by applyRouting()
            playEl.volume = Math.max(0, Math.min(1, Number(this.config.masterVolume ?? 1.0)));
            playEl.srcObject = audioOnly;
            playEl.style.display = 'none';
            if (typeof document !== 'undefined' && document.body) {
                document.body.appendChild(playEl);
            }

            const entry = {
                streamId,
                audioTrackId: audioTracks[0].id,
                playEl,
                source: null,
                analyser: null,
                sinkGain: null,
                freqBuf: new Uint8Array(128),
                prevSpec: new Float32Array(128),
                timeBuf: new Float32Array(256),
                onsetRing: new Float32Array(this.ringSize),
                ringIdx: 0,
                ringCount: 0,
                rmsLevel: 0,
                blocked: false
            };

            const ctx = this.ensureContext();
            if (ctx) {
                try {
                    const source = ctx.createMediaStreamSource(audioOnly);
                    const analyser = ctx.createAnalyser();
                    analyser.fftSize = 256;
                    analyser.smoothingTimeConstant = 0.35;
                    // Route analyser to a zero-gain sink so Chromium keeps pulling samples without double output
                    const sinkGain = ctx.createGain();
                    sinkGain.gain.value = 0.0;
                    source.connect(analyser);
                    analyser.connect(sinkGain);
                    sinkGain.connect(ctx.destination);

                    entry.source = source;
                    entry.analyser = analyser;
                    entry.sinkGain = sinkGain;
                    entry.freqBuf = new Uint8Array(analyser.frequencyBinCount);
                    entry.prevSpec = new Float32Array(analyser.frequencyBinCount);
                    entry.timeBuf = new Float32Array(analyser.fftSize);
                    if (ctx.state === 'suspended') {
                        ctx.resume().catch(() => {});
                    }
                } catch (_) {}
            }

            this.tracks.set(streamId, entry);
            this.applyRouting();

            playEl.play().then(() => {
                entry.blocked = false;
                this.audioBlocked = Array.from(this.tracks.values()).some(t => t.blocked);
            }).catch(() => {
                entry.blocked = true;
                this.audioBlocked = true;
            });
        }

        detachStream(streamId) {
            const e = this.tracks.get(streamId);
            if (!e) return;
            try { e.source?.disconnect(); } catch (_) {}
            try { e.analyser?.disconnect(); } catch (_) {}
            try { e.sinkGain?.disconnect(); } catch (_) {}
            try {
                if (e.playEl) {
                    e.playEl.pause();
                    e.playEl.srcObject = null;
                    e.playEl.remove();
                }
            } catch (_) {}
            this.tracks.delete(streamId);
            this.audioBlocked = Array.from(this.tracks.values()).some(t => t.blocked);
            this.applyRouting();
        }

        updateConfig(partial) {
            Object.assign(this.config, partial || {});
            this.applyRouting();
        }

        applyRouting() {
            const masterVol = this.config.muted ? 0 : Math.max(0, Math.min(1, Number(this.config.masterVolume ?? 1.0)));
            const focus = this.getActiveFocusId();
            const mixCount = Math.max(1, this.tracks.size);
            for (const [sid, entry] of this.tracks.entries()) {
                if (!entry.playEl) continue;
                const audible = !this.config.muted && masterVol > 0.001 &&
                    (this.config.mode === 'MIX_SYNC' || sid === focus);
                entry.playEl.muted = !audible;
                const targetVol = this.config.mode === 'MIX_SYNC'
                    ? (masterVol / Math.sqrt(mixCount))
                    : masterVol;
                entry.playEl.volume = Math.max(0, Math.min(1, targetVol));
            }
        }

        _startSamplingLoop() {
            if (this.sampleTimer) clearInterval(this.sampleTimer);
            this.sampleTimer = setInterval(() => {
                for (const entry of this.tracks.values()) {
                    if (!entry.analyser) continue;
                    entry.analyser.getByteFrequencyData(entry.freqBuf);
                    // Focus on musical beat/melody bins (bins 1..48 ≈ 180Hz..9kHz at 48kHz/256)
                    let flux = 0;
                    const maxBin = Math.min(48, entry.freqBuf.length);
                    for (let i = 1; i < maxBin; i++) {
                        const v = entry.freqBuf[i] / 255.0;
                        const diff = v - entry.prevSpec[i];
                        if (diff > 0) flux += diff;
                        entry.prevSpec[i] = v;
                    }
                    entry.onsetRing[entry.ringIdx] = flux;
                    entry.ringIdx = (entry.ringIdx + 1) % this.ringSize;
                    if (entry.ringCount < this.ringSize) entry.ringCount++;

                    entry.analyser.getFloatTimeDomainData(entry.timeBuf);
                    let sum = 0;
                    for (let i = 0; i < entry.timeBuf.length; i++) sum += entry.timeBuf[i] * entry.timeBuf[i];
                    entry.rmsLevel = Math.min(1, Math.sqrt(sum / entry.timeBuf.length) * 3.8);
                }
            }, this.stepMs);
        }

        getLevels() {
            const out = {};
            for (const [sid, e] of this.tracks.entries()) {
                out[sid] = e.rmsLevel || 0;
            }
            return out;
        }

        _linearizeOnset(entry, length) {
            const n = Math.min(length, entry.ringCount);
            const arr = new Float32Array(n);
            const start = (entry.ringIdx - n + this.ringSize) % this.ringSize;
            let mean = 0;
            for (let i = 0; i < n; i++) {
                const v = entry.onsetRing[(start + i) % this.ringSize];
                arr[i] = v;
                mean += v;
            }
            mean /= Math.max(1, n);
            // Zero-mean normalization suppresses constant background noise & volume differences
            for (let i = 0; i < n; i++) {
                arr[i] = Math.max(0, arr[i] - mean * 0.65);
            }
            return arr;
        }

        /**
         * Wide-window ±10s Spectral Onset Cross-Correlation (NCC).
         * Accounts for currently applied SFU `existingDelaysMs` so repeated calibrations
         * iteratively converge to ±10ms precision!
         */
        async calibrateGameplaySync(existingDelaysMs = {}, options = {}) {
            await this.resume();
            const activeIds = Array.from(this.tracks.keys());
            if (activeIds.length < 2) {
                return { ok: false, reason: 'need_two_audio', message: '需至少 2 路携带游戏音频的画面进行声纹同步' };
            }

            // Ensure at least 2.6s of audio history has been buffered
            const minNeededSamples = 260;
            let minReady = Math.min(...activeIds.map(id => this.tracks.get(id).ringCount));
            if (minReady < minNeededSamples) {
                const waitMs = Math.min(2600, (minNeededSamples - minReady) * this.stepMs + 150);
                await new Promise(r => setTimeout(r, waitMs));
            }

            const maxSearchMs = Math.min(10000, Number(options.maxSearchMs || 10000));
            const maxLagSteps = Math.floor(maxSearchMs / this.stepMs);
            const commonLen = Math.min(...activeIds.map(id => this.tracks.get(id).ringCount));
            if (commonLen < 120) {
                return { ok: false, reason: 'insufficient_audio', message: '音频采样时间不足，请等待 2 秒后重试' };
            }

            const sigs = {};
            const energies = {};
            for (const id of activeIds) {
                const s = this._linearizeOnset(this.tracks.get(id), commonLen);
                let energy = 0;
                for (let i = 0; i < s.length; i++) energy += s[i] * s[i];
                sigs[id] = s;
                energies[id] = energy;
            }

            // Choose reference stream with strongest musical activity
            let refId = activeIds[0];
            for (const id of activeIds) {
                if (energies[id] > energies[refId]) refId = id;
            }
            if (energies[refId] < 1e-4) {
                return { ok: false, reason: 'silence', message: '当前各路音频静音或音量过低，无法进行波形对齐' };
            }

            const refSig = sigs[refId];
            // residualOffset[id]: positive means stream `id` is currently AHEAD of `refId` (needs MORE delay)
            const residualOffsetsMs = { [refId]: 0 };
            const confidences = { [refId]: 1.0 };

            const evalCorr = (a, b, lag) => {
                let num = 0, denA = 0, denB = 0, cnt = 0;
                const iStart = Math.max(0, -lag);
                const iEnd = Math.min(a.length, b.length - lag);
                if (iEnd - iStart < 80) return -1;
                for (let i = iStart; i < iEnd; i++) {
                    const va = a[i];
                    const vb = b[i + lag];
                    num += va * vb;
                    denA += va * va;
                    denB += vb * vb;
                    cnt++;
                }
                if (cnt < 80 || denA < 1e-5 || denB < 1e-5) return -1;
                return num / Math.sqrt(denA * denB);
            };

            const effMaxLag = Math.min(maxLagSteps, Math.floor(commonLen * 0.72));
            for (const id of activeIds) {
                if (id === refId) continue;
                const sig = sigs[id];
                // Stage 1: Coarse sweep every 3 steps (30ms) across ±10s
                let bestLag = 0;
                let bestCorr = -1;
                for (let lag = -effMaxLag; lag <= effMaxLag; lag += 3) {
                    const c = evalCorr(refSig, sig, lag);
                    if (c > bestCorr) {
                        bestCorr = c;
                        bestLag = lag;
                    }
                }
                // Stage 2: Fine 1-step (10ms) refinement around peak ±60ms
                const fineLo = Math.max(-effMaxLag, bestLag - 6);
                const fineHi = Math.min(effMaxLag, bestLag + 6);
                for (let lag = fineLo; lag <= fineHi; lag++) {
                    const c = evalCorr(refSig, sig, lag);
                    if (c > bestCorr) {
                        bestCorr = c;
                        bestLag = lag;
                    }
                }
                // If sig[i + lag] matches ref[i] with lag > 0, then `sig` happens LATER than `ref` by `lag` steps.
                // Therefore `sig` is BEHIND `ref` by `lag * stepMs` (residualOffset = -lag * stepMs).
                residualOffsetsMs[id] = -bestLag * this.stepMs;
                confidences[id] = Math.max(0, Number(bestCorr.toFixed(3)));
            }

            const minConf = Math.min(...Object.values(confidences));
            if (minConf < 0.28) {
                return {
                    ok: false,
                    reason: 'low_correlation',
                    confidence: minConf,
                    message: `音频相关性偏低 (${(minConf * 100).toFixed(0)}%)，请确认选手正在游玩同一首歌曲`
                };
            }

            // Combine with existing SFU delays so the slowest player normalizes to 0ms!
            const rawTotal = {};
            for (const id of activeIds) {
                rawTotal[id] = Number(existingDelaysMs[id] || 0) + residualOffsetsMs[id];
            }
            const minTotal = Math.min(...Object.values(rawTotal));
            const delaysMs = {};
            for (const id of activeIds) {
                delaysMs[id] = Math.max(0, Math.min(11500, Math.round((rawTotal[id] - minTotal) / 10) * 10));
            }

            return {
                ok: true,
                method: 'AUDIO_ONSET_NCC',
                confidence: minConf,
                confidences,
                delaysMs,
                message: `声纹同步锁定成功（置信度 ${Math.round(minConf * 100)}%）`
            };
        }

        destroy() {
            if (this.sampleTimer) clearInterval(this.sampleTimer);
            for (const sid of Array.from(this.tracks.keys())) this.detachStream(sid);
            if (this.ctx) {
                this.ctx.close().catch(() => {});
                this.ctx = null;
            }
        }
    }

    // ========================================================================
    // 2. DuelRoomClient: WebSocket Signaling + Synced Multi-Stream WebRTC
    // ========================================================================
    class DuelRoomClient {
        constructor(options = {}) {
            this.roomCode = (options.roomCode || '').trim().toUpperCase();
            this.password = options.password || '';
            this.displayName = options.displayName || 'AstroDX 观战舞台';
            this.platform = options.platform || 'web';
            this.synced = options.synced !== false;

            this.onStatus = options.onStatus || (() => {});
            this.onRoomState = options.onRoomState || (() => {});
            this.onDuelState = options.onDuelState || (() => {});
            this.onDuelCommand = options.onDuelCommand || (() => {});
            this.onDuelNotice = options.onDuelNotice || (() => {});
            this.onStreamMedia = options.onStreamMedia || (() => {});
            this.onStreamRemoved = options.onStreamRemoved || (() => {});
            this.onError = options.onError || (() => {});

            this.ws = null;
            this.peerId = null;
            this.iceServers = [];
            this.roomSnapshot = null;
            this.subscribers = new Map(); // streamId -> { pc, stream, info, pendingIce }
            this.closed = false;
            this.reconnectTimer = null;
            this.pingTimer = null;
        }

        connect() {
            this.closed = false;
            this._open();
        }

        disconnect() {
            this.closed = true;
            if (this.reconnectTimer) { clearTimeout(this.reconnectTimer); this.reconnectTimer = null; }
            if (this.pingTimer) { clearInterval(this.pingTimer); this.pingTimer = null; }
            for (const sid of Array.from(this.subscribers.keys())) this.unsubscribe(sid);
            if (this.ws) { try { this.ws.close(); } catch (_) {} this.ws = null; }
        }

        _wsUrl() {
            const proto = global.location.protocol === 'https:' ? 'wss:' : 'ws:';
            return `${proto}//${global.location.host}/ws`;
        }

        _open() {
            if (this.closed || !this.roomCode) return;
            this.onStatus('connecting', `正在连接对决房间 #${this.roomCode}...`);
            try {
                this.ws = new WebSocket(this._wsUrl());
            } catch (e) {
                this.onError(e.message);
                this._scheduleReconnect();
                return;
            }
            this.ws.onopen = () => {
                if (this.pingTimer) clearInterval(this.pingTimer);
                this.pingTimer = setInterval(() => this.send('ping', { clientTsMs: Date.now() }), 15000);
            };
            this.ws.onmessage = (ev) => {
                let env;
                try { env = JSON.parse(ev.data); } catch (_) { return; }
                this._handle(env);
            };
            this.ws.onclose = () => {
                if (this.pingTimer) { clearInterval(this.pingTimer); this.pingTimer = null; }
                if (!this.closed) {
                    this.onStatus('reconnecting', '连接中断，正在自动重连...');
                    this._scheduleReconnect();
                }
            };
        }

        _scheduleReconnect() {
            if (this.closed || this.reconnectTimer) return;
            this.reconnectTimer = setTimeout(() => {
                this.reconnectTimer = null;
                this._open();
            }, 2200);
        }

        send(type, payload, reqId = '') {
            if (!this.ws || this.ws.readyState !== WebSocket.OPEN) return false;
            const frame = { type, payload };
            if (reqId) frame.requestId = reqId;
            this.ws.send(JSON.stringify(frame));
            return true;
        }

        sendSyncDelays(delaysMs) {
            return this.send('stream.sync.set', { delaysMs }, randId('sync'));
        }

        sendDuelUpdate(partial) {
            return this.send('duel.update', partial, randId('duel'));
        }

        sendDuelReset(clearSong = false) {
            return this.send('duel.reset', { clearSong }, randId('rst'));
        }

        sendDuelNotice(payload) {
            return this.send('duel.notice', payload, randId('ntc'));
        }

        _handle(env) {
            const { type, payload } = env;
            switch (type) {
                case 'welcome':
                    this.peerId = payload.peerId;
                    this.iceServers = payload.iceServers || [];
                    this.send('room.join', {
                        roomCode: this.roomCode,
                        displayName: this.displayName,
                        platform: this.platform,
                        password: this.password
                    }, randId('join'));
                    break;
                case 'room.state':
                    this.roomSnapshot = payload;
                    this.onStatus('connected', `已连接 #${payload.roomCode} · ${(payload.streams || []).length} 位选手在线`);
                    this.onRoomState(payload);
                    if (payload.duelState) this.onDuelState(payload.duelState);
                    this._syncSubs(payload.streams || []);
                    break;
                case 'duel.state':
                    if (payload) this.onDuelState(payload);
                    break;
                case 'duel.command':
                    if (payload) this.onDuelCommand(payload);
                    break;
                case 'duel.notice':
                    if (payload) this.onDuelNotice(payload);
                    break;
                case 'webrtc.offer':
                    if (payload && payload.role === 'subscribe') {
                        this._handleSubOffer(payload.streamId, payload.sdp);
                    }
                    break;
                case 'webrtc.ice':
                    if (payload && payload.role === 'subscribe') {
                        this._handleSubIce(payload.streamId, payload.candidate);
                    }
                    break;
                case 'error':
                    if (payload?.code === 'room_not_found') {
                        this.onStatus('waiting', `等待房间 #${this.roomCode} 创建...`);
                        setTimeout(() => {
                            if (!this.closed && this.ws && this.ws.readyState === WebSocket.OPEN && !this.roomSnapshot) {
                                this.send('room.join', {
                                    roomCode: this.roomCode,
                                    displayName: this.displayName,
                                    platform: this.platform,
                                    password: this.password
                                }, randId('join'));
                            }
                        }, 2500);
                    } else if (payload?.message) {
                        this.onError(payload.message);
                    }
                    break;
            }
        }

        _syncSubs(streams) {
            const activeIds = new Set();
            for (const st of streams) {
                activeIds.add(st.streamId);
                const ex = this.subscribers.get(st.streamId);
                if (!ex) this.subscribe(st);
                else ex.info = st;
            }
            for (const sid of Array.from(this.subscribers.keys())) {
                if (!activeIds.has(sid)) this.unsubscribe(sid);
            }
        }

        subscribe(streamInfo) {
            const sid = streamInfo.streamId;
            if (this.subscribers.has(sid)) return;
            this.subscribers.set(sid, {
                streamId: sid,
                info: streamInfo,
                pc: null,
                stream: new MediaStream(),
                pendingIce: []
            });
            this.send('stream.subscribe', { streamId: sid, synced: this.synced }, randId('sub'));
        }

        unsubscribe(streamId) {
            const sub = this.subscribers.get(streamId);
            if (!sub) return;
            this.subscribers.delete(streamId);
            this.send('stream.unsubscribe', { streamId });
            if (sub.pc) { try { sub.pc.close(); } catch (_) {} }
            this.onStreamRemoved(streamId);
        }

        async _handleSubOffer(streamId, sdp) {
            let sub = this.subscribers.get(streamId);
            if (!sub) {
                sub = { streamId, info: { streamId }, pc: null, stream: new MediaStream(), pendingIce: [] };
                this.subscribers.set(streamId, sub);
            }
            if (sub.pc) { try { sub.pc.close(); } catch (_) {} }

            const pc = new RTCPeerConnection(toRtcConfig(this.iceServers));
            sub.pc = pc;
            sub.stream = new MediaStream();

            pc.onicecandidate = (ev) => {
                if (ev.candidate && ev.candidate.candidate) {
                    this.send('webrtc.ice', {
                        role: 'subscribe',
                        streamId,
                        candidate: {
                            candidate: ev.candidate.candidate,
                            sdpMid: ev.candidate.sdpMid,
                            sdpMLineIndex: ev.candidate.sdpMLineIndex
                        }
                    });
                }
            };

            pc.ontrack = (ev) => {
                if (ev.track && !sub.stream.getTracks().some(t => t.id === ev.track.id)) {
                    sub.stream.addTrack(ev.track);
                }
                this.onStreamMedia(sub.info, sub.stream, pc);
            };

            pc.onconnectionstatechange = () => {
                if (pc.connectionState === 'connected') {
                    this.send('stream.keyframe', { streamId });
                } else if (pc.connectionState === 'failed') {
                    setTimeout(() => {
                        if (!this.closed && this.subscribers.has(streamId)) {
                            const info = sub.info;
                            this.unsubscribe(streamId);
                            this.subscribe(info);
                        }
                    }, 1800);
                }
            };

            try {
                await pc.setRemoteDescription(new RTCSessionDescription({ type: 'offer', sdp }));
                for (const c of sub.pendingIce) {
                    await pc.addIceCandidate(new RTCIceCandidate(c)).catch(() => {});
                }
                sub.pendingIce = [];
                const ans = await pc.createAnswer();
                await pc.setLocalDescription(ans);
                this.send('webrtc.answer', {
                    role: 'subscribe',
                    streamId,
                    type: 'answer',
                    sdp: pc.localDescription.sdp
                });
            } catch (e) {
                this.onError('订阅流失败: ' + e.message);
            }
        }

        async _handleSubIce(streamId, cand) {
            const sub = this.subscribers.get(streamId);
            if (!sub || !cand || !cand.candidate) return;
            if (sub.pc && sub.pc.remoteDescription) {
                await sub.pc.addIceCandidate(new RTCIceCandidate(cand)).catch(() => {});
            } else {
                sub.pendingIce.push(cand);
            }
        }
    }

    global.AstraDuelRTC = {
        DuelAudioSyncEngine,
        DuelRoomClient
    };
})(window);
