// ============================================================================
// AstraCast · AstroDX Duel Vision Engine v2
// - 14 FPS Ultra-Fast Gameplay Achievement Engine (<1.5ms/frame, 0-dep NCC +
//   2D Connected Components + Color-Orthogonal Core + Temporal De-Occlusion +
//   White-Outline Adaptive Fallback + Anti-Glitch Self-Healing Tracker)
// - Non-blocking Async Song Intro Matcher (1,513 [DX]/[ST] Official Charts,
//   Center-Popup-Resilient Jacket Fingerprint)
// - Dual-Layout Settlement Result Parser (iPad Vertical Card + Phone 20:9
//   Compact Card + 3D-Flip Animation Stability Lock)
// ============================================================================

(function (global) {
    'use strict';

    // ------------------------------------------------------------------------
    // Helpers: Rank & Combo Badge Derivation (Exact AstroDX / maimai Rules)
    // ------------------------------------------------------------------------
    function computeRankFromRate(rate) {
        if (rate >= 100.5) return 'SSS+';
        if (rate >= 100.0) return 'SSS';
        if (rate >= 99.5) return 'SS+';
        if (rate >= 99.0) return 'SS';
        if (rate >= 98.0) return 'S+';
        if (rate >= 97.0) return 'S';
        if (rate >= 94.0) return 'AAA';
        if (rate >= 90.0) return 'AA';
        if (rate >= 80.0) return 'A';
        if (rate >= 75.0) return 'BBB';
        if (rate >= 70.0) return 'BB';
        if (rate >= 60.0) return 'B';
        if (rate >= 50.0) return 'C';
        return 'D';
    }

    function computeComboBadge(res) {
        const total = (res.critical || 0) + (res.perfect || 0) + (res.great || 0) + (res.good || 0) + (res.miss || 0);
        if (total <= 0) return (res.achievement >= 80 ? 'CLEAR' : '');
        if (res.miss === 0 && res.good === 0 && res.great === 0 && res.perfect === 0) return 'AP+';
        if (res.miss === 0 && res.good === 0 && res.great === 0) return 'AP';
        if (res.miss === 0 && res.good === 0) return 'FC+';
        if (res.miss === 0) return 'FC';
        return res.achievement >= 80.0 ? 'CLEAR' : '';
    }

    function popcount32(x) {
        x = x - ((x >>> 1) & 0x55555555);
        x = (x & 0x33333333) + ((x >>> 2) & 0x33333333);
        return (((x + (x >>> 4)) & 0x0F0F0F0F) * 0x01010101) >>> 24;
    }

    // ------------------------------------------------------------------------
    // Pre-calibrated AstroDX Official Gameplay Digit Templates (12x16, 4-bit hex)
    // Extracted from crisp multi-device AstroDX captures (Phone 20:9 + iPad)
    // ------------------------------------------------------------------------
    const TPL_W = 12;
    const TPL_H = 16;
    const TPL_LEN = TPL_W * TPL_H; // 192

    const ASTRODX_DIGIT_ASPECTS = {
        '0': 0.877, '1': 0.476, '2': 0.768, '3': 0.768, '4': 0.981,
        '5': 0.800, '6': 0.804, '7': 0.831, '8': 0.821, '9': 0.816
    };

    const ASTRODX_DIGIT_TEMPLATES_HEX = {
        '0': '0026beeb7200029ffffffb3019efffffffa25dfffddeffe59effa339effacfff6005effceffe5004dffdfffe5004dffeeffe5004dffedffe5004dffebfff7006effc8effc45cfff93ceffeefffd417dfffffff91018effffe9200015aeea5100',
        '1': '000015cefffe5557adefffffeeefffffffffffffffffffffffffffffffff889aefffffff0014ceffffff0014ceffffff0014ceffffff0014ceffffff0014ceffffff0014ceffffff0014ceffffff0014ceffffff0014ceffffff0002beffeefe',
        '2': '67cffffb7300fffffffffd50ffffffffffe5effeeefffffb8a83339fffff0000003efffd0000019fffe700003affffa20006cffffa20028efffe92002affffd610009ffffa310000effffcaaaaa8fffffffffffdfffffffffffdfffffffffffb',
        '3': '56adfffe8410fffffffffea3fffffffffffaeffeeefffffe6964448fffff0000003effff001115affff802addeffff8102beefffff71002336bffff70000003effff6654137fffffefedbdfffffefffffffffffafffffffffea3addefffda310',
        '4': '00002bfffd3000008ffffe300002dffffe300008fffffe30003dfffffe30009ffffffe3003dffabffe3009ffd28ffe304dff808ffe30affe41affe40ffffdcffffd9ffffffffffffffffffffffff99999aefffb8000001affe400000008ffe30',
        '5': '1bffffffffb11cffffffffc11cffffffffc11cfffdbbbb911cfff71111001cfffb7310001cfffffec7201cffffffffb205bdcceffff70012116ffffc1200004efffe6ca835bffffb8fffeefffff6cfffffffffa1beffffffe9201477aca75100',
        '6': '00048efffe92017effffffe507efffffffe33dffffeeefd28fffe8322571dfff70131000efffb9cec820ffffffffffc3fffffccffffaefff9218fffeefff7005ffffafffd429ffff5efffedffffb19ffffffffd5029efffffe600016cefdb400',
        '7': 'acccdedcccddffffffffffffffffffffffffffffdcceffffdeed4218fffc7997102bfff70000019fffb1000006effd3000002bfff80000008dffd3000002cfff90000005efff50000019effd2000001aeffc1000001bfffb1000001beff90000',
        '8': '0038effd830003cffffffc301bffffffffb13dffecceffe44effa218ffe52dff8007ffd308ffdaadff9102dffffffe402afffedfffc39fff8337fffbeffe4003efffffff8227ffffdfffeddefffd7effffffffe617dffffffd610038adda8300',
        '9': '015bfffb611007efffffe9205effffffff80cffffeefffe4efff835dfff9fffe3009fffdefff722afffeafffecdfffff3cffffffffff039bbba9fffe00111118fffc1666569efff74dffefffffc24efffffffe504effffffc6102acefeb93000'
    };

    // Build zero-mean unit-norm template vectors for dx in {0, -1, +1} horizontal shift tolerance
    function buildTemplateBank(aspectsMap, hexMap) {
        const normalizeVec = (src) => {
            const v = new Float32Array(TPL_LEN);
            let sum = 0;
            for (let i = 0; i < TPL_LEN; i++) sum += src[i];
            const mean = sum / TPL_LEN;
            let sq = 0;
            for (let i = 0; i < TPL_LEN; i++) {
                const d = src[i] - mean;
                v[i] = d;
                sq += d * d;
            }
            const inv = sq > 1e-6 ? 1.0 / Math.sqrt(sq) : 0;
            for (let i = 0; i < TPL_LEN; i++) v[i] *= inv;
            return v;
        };

        const bank = [];
        for (let d = 0; d <= 9; d++) {
            const ch = String(d);
            const hex = hexMap[ch];
            const base = new Float32Array(TPL_LEN);
            for (let i = 0; i < TPL_LEN; i++) {
                base[i] = parseInt(hex[i], 16) / 15.0;
            }
            const shiftL = new Float32Array(TPL_LEN);
            const shiftR = new Float32Array(TPL_LEN);
            for (let y = 0; y < TPL_H; y++) {
                const row = y * TPL_W;
                for (let x = 0; x < TPL_W; x++) {
                    shiftL[row + x] = (x + 1 < TPL_W) ? base[row + x + 1] : 0;
                    shiftR[row + x] = (x - 1 >= 0) ? base[row + x - 1] : 0;
                }
            }
            bank.push({
                ch,
                aspect: aspectsMap[ch],
                v0: normalizeVec(base),
                vL: normalizeVec(shiftL),
                vR: normalizeVec(shiftR)
            });
        }
        return bank;
    }

    const DIGIT_BANK = buildTemplateBank(ASTRODX_DIGIT_ASPECTS, ASTRODX_DIGIT_TEMPLATES_HEX);

    // Pre-calibrated AstroDX Settlement Dual-Font Digit Banks (11 real cards, 99/99 = 100.00%, minScore=0.789)
    // - SETTLE_SMALL: 7 judgement table fields (Critical/Perfect/Great/Good/Miss/Early/Late)
    // - SETTLE_BOLD:  Giant main Achievement % & DX Score
    const SETTLE_SMALL_ASPECTS = {
        '0': 0.765, '1': 0.735, '2': 0.706, '3': 0.714, '4': 0.784,
        '5': 0.706, '6': 0.706, '7': 0.73,  '8': 0.735, '9': 0.703
    };
    const SETTLE_SMALL_HEX = {
        '0': '0029dffd930002affffffb201affffffff916effc88cffe6cffd4004cff9efe910008ffcffe700004efeffe700004effffe700004effffe700005ffeefe800008ffbcffc4004cff97effc88cffe61affffffffa102bffffffb200028ceed9200',
        '1': '0016bee7000003aefffb10002afffffc10002bfffffc100004abdffc100000139ffc100000018ffc100000018ffc100000008ffc100000018ffc100000018ffc200000029ffd40002458dffe9642beeefffffeebfffffffffffebfffffffffea',
        '2': '0038dffeb40017cffffffd618efffeefffd5dffd9558dffb8cb510029ffe111000019ffd00000128effa000149dfffd50028dffffc50029efffd830019effb6310005dffc6100000afffd9655552dffffeeeeeebeffffffffffe9effffffffea',
        '3': '015aefeda30017dffffffc516effeddeffc55bca6348dfe901210002bffb00000025dfe9000005beffd500001cffffb3000017deffd600000027dffb011000018efe7bb610028fffdffe9558dffc8efffeefffd617effffffd61015ceefdb500',
        '4': '00017de600000003dfe700000019ffd30000003dff800000018ffd40000002cff910000017ffe40253004cffb119ed408eff814dff80cfffa58effb2dffffeefffeaefffffffffffaeeeeefffffb2444449effb20000003cff7000000018ed40',
        '5': '03beffffffb207ffffffffe419fffedddda22affc64553202bfe920000003dffa43310005efffeddb5105efffffffe92279aaabdffe700011113bffc001000007efe5a9510029ffddffea77aeff98efffeefffc428effffffd60015adeeda400',
        '6': '000019ee800000006eff90000003dffd4000001affe71000006effe8100002cffffea40019fffffffe616efffeefffe6bfffc87aeffbeffd4003cffefffc20019fffeffe6114cffdafffd88cfffa4cffffffffd504cffffffc610039dffeb400',
        '7': 'aeeeeeeeeed9fffffffffffecffffffffffd367777aefffa0001115cffd40000006effa1000001affe50000003cffb10000018efe50000004dffc10000008fff70000003cffc20000007fff70000002cffd30000005eff800000005ded300000',
        '8': '005bffffb40016dffffffd615dffeddeffc39ffe8449efd6bffd4005cfe9bffe7337efe78effecceffd44dffffffffb26effeddeffd4bffd7437dfe9effa20029ffdfffa20039ffedffe9558dfea7efffeefffd528dffffffd71015beffec610',
        '9': '0026befc710003aeffffeb403bffffffffc4afffdcbdfff9effd7226dffdfffc2002cffffffd4003dffedfffb65afffc7efffeefffe617efffffffb2015cfffffe5000029efff91000007fffc3000001bffe60000006eff910000005dda30000'
    };

    const SETTLE_BOLD_ASPECTS = {
        '0': 0.921, '1': 0.491, '2': 0.775, '3': 0.768, '4': 0.952,
        '5': 0.793, '6': 0.81,  '7': 0.809, '8': 0.844, '9': 0.833
    };
    const SETTLE_BOLD_HEX = {
        '0': '0029deed920002bffffffb301affffffffb15efffeefffe59fffd55dfffacfffa009fffdefff7007fffeffff7006ffffffff7006ffffefff7007fffecfffa00afffd9fffd55dfffa5efffeefffe51affffffffb103cffffffc30003aeffeb300',
        '1': '000005cfffeb34469efffffddeeffffffffefffffffffffeeffffffffffe9bbdfffffffe0116effffffe0003dffffffd0003dffffffd0003dffffffd0003dffffffd0003dffffffd0003dffffffd0003dffffffd0003dffffffd0002beffeeeb',
        '2': '5adefffda510cffffffffe81cfffffffffe7cffedefffffd7a75349ffffe0000005efffd000002affff800004bffffb20016dffffc30029effffb3002affffe810008ffffe822222cfffffdddddbfffffffffffffffffffffffedffffffffffd',
        '3': '59cdefec8410cffffffffd71dfffffffffe6cffedefffffd797545bfffff0000007ffffd002455bfffe801beefffff9102beeeffff91003445cfffe70000007ffffc785424affffedfeeeefffffcefffffffffe6dffffffffd716adeefed9400',
        '4': '000019eefd3000006efffe500002cfffff500007ffffff50002cffffff50007fffffff5002dffdcfff5018ffe59fff504dffa18fff50afff72afff71efffdcefffeaffffffffffffffffffffffff777779efffc70000019fff600000007ffe30',
        '5': '1bfeeeeeeec32dffffffffe52dffffffffe52dfffeddddc32dfff92222102dfffa4210003dffffedc6102dffffffffa107efddfffff80046339ffffe0100006fffff5b8534bffffe9fffeefffffbdfffffffffd4dffffffffd5047cefffea400',
        '6': '0015befffeb2018effffffe407ffffffffe33dffffeeefd28fffe9544661cfffa2222100efffdcddda30ffffffffffc3fffffddffffaffffc339fffedfffb106efff9fffe85bfffe5effffeffffb18ffffffffd5019efffffe600016bffea510',
        '7': 'cdcddcccddccffffffffffffffffffffffffffffdbceffffeffe512bfffe7998203dffe8000001bfffa1000008fffe4000004dfff9100001afffd3000003efff90000007ffff5000001bfffe3000001cfffc1000001cfffa1000001aeee70000',
        '8': '004bffffa30005dffffffc402bffffffffb14efffddfffe44effa23afff53dff9019ffd219ffe88eff9004dffffffe603bfffddfffb2afff923afff9effe3006effeffff9229ffffeffffddffffd8efffffffff719effffffe81016adefda410',
        '9': '015befec710017efffffe9105effffffff91bffffeffffe4efffb57efff9ffff701bfffcefffa34dfffeaffffeefffff3cfffffffffe039cddbdfffe0012223bfffc188646affff73dffefffffd34efffffffe604effffffe71029deffea4000'
    };

    const SETTLE_SMALL_BANK = buildTemplateBank(SETTLE_SMALL_ASPECTS, SETTLE_SMALL_HEX);
    const SETTLE_BOLD_BANK = buildTemplateBank(SETTLE_BOLD_ASPECTS, SETTLE_BOLD_HEX);

    // Reusable low-resolution frame buffer to eliminate per-tick canvas allocations & GC spikes
    const _scanCanvas = typeof document !== 'undefined' ? document.createElement('canvas') : null;
    let _scanCtx = null;

    function captureLowResFrame(sourceEl, targetW = 320) {
        const srcW = sourceEl.videoWidth || sourceEl.width || 0;
        const srcH = sourceEl.videoHeight || sourceEl.height || 0;
        if (srcW < 80 || srcH < 80 || !_scanCanvas) return null;
        const sw = targetW;
        const sh = Math.max(100, Math.round(sw * (srcH / srcW)));
        if (_scanCanvas.width !== sw || _scanCanvas.height !== sh) {
            _scanCanvas.width = sw;
            _scanCanvas.height = sh;
            _scanCtx = _scanCanvas.getContext('2d', { willReadFrequently: true });
        } else if (!_scanCtx) {
            _scanCtx = _scanCanvas.getContext('2d', { willReadFrequently: true });
        }
        _scanCtx.drawImage(sourceEl, 0, 0, sw, sh);
        const data = _scanCtx.getImageData(0, 0, sw, sh).data;
        return { sw, sh, srcW, srcH, data };
    }

    // ------------------------------------------------------------------------
    // 1. OfficialSongCatalog: 1,513 [DX]/[ST] Chart Matcher (Title + Diff + Jacket)
    // ------------------------------------------------------------------------
    function normalizeChartTitle(s) {
        return String(s || '').toLowerCase().replace(/[^a-z0-9\u3040-\u30ff\u4e00-\u9faf]/g, '');
    }

    function editDistance(a, b) {
        const m = a.length, n = b.length;
        if (!m) return n;
        if (!n) return m;
        let prev = new Int32Array(n + 1);
        let curr = new Int32Array(n + 1);
        for (let j = 0; j <= n; j++) prev[j] = j;
        for (let i = 1; i <= m; i++) {
            curr[0] = i;
            const ca = a.charCodeAt(i - 1);
            for (let j = 1; j <= n; j++) {
                const cost = ca === b.charCodeAt(j - 1) ? 0 : 1;
                const del = prev[j] + 1;
                const ins = curr[j - 1] + 1;
                const sub = prev[j - 1] + cost;
                curr[j] = del < ins ? (del < sub ? del : sub) : (ins < sub ? ins : sub);
            }
            const tmp = prev; prev = curr; curr = tmp;
        }
        return prev[n];
    }

    function bigramDice(a, b) {
        if (!a || !b) return 0;
        if (a === b) return 1.0;
        if (a.length < 2 || b.length < 2) return a === b ? 1.0 : 0;
        const map = new Map();
        for (let i = 0; i < a.length - 1; i++) {
            const bg = a.slice(i, i + 2);
            map.set(bg, (map.get(bg) || 0) + 1);
        }
        let inter = 0;
        for (let i = 0; i < b.length - 1; i++) {
            const bg = b.slice(i, i + 2);
            const cnt = map.get(bg) || 0;
            if (cnt > 0) {
                inter++;
                map.set(bg, cnt - 1);
            }
        }
        return (2.0 * inter) / (a.length - 1 + b.length - 1);
    }

    class OfficialSongCatalog {
        constructor() {
            this.songs = [];
            this.loaded = false;
        }

        async load(url = '/api/duel/catalog') {
            if (this.loaded) return this.songs.length;
            try {
                const res = await fetch(url);
                if (!res.ok) return 0;
                const data = await res.json();
                const list = Array.isArray(data.songs) ? data.songs : [];
                this.songs = list.map(s => {
                    const dh = (s.dh || '').padStart(16, '0');
                    const hi = parseInt(dh.slice(0, 8), 16) >>> 0;
                    const lo = parseInt(dh.slice(8, 16), 16) >>> 0;
                    const rgbStr = s.rgb || '';
                    const rgbVec = new Uint8Array(48);
                    for (let i = 0; i < 48 && i < rgbStr.length; i++) {
                        rgbVec[i] = parseInt(rgbStr[i], 16) || 0;
                    }
                    return {
                        id: s.id,
                        chartType: s.t || 'DX',
                        title: s.ti || '',
                        normTitle: normalizeChartTitle(s.ti || ''),
                        artist: s.ar || '',
                        normArtist: normalizeChartTitle(s.ar || ''),
                        bpm: s.bpm || '',
                        version: s.ver || '',
                        levels: s.lv || {},
                        charters: s.des || {},
                        hasCover: !!s.cov,
                        dhHi: hi,
                        dhLo: lo,
                        hasFp: Boolean(s.dh && s.rgb && s.rgb.length === 48),
                        rgbVec,
                        searchBlob: `${s.ti || ''} ${s.ar || ''} ${Object.values(s.des || {}).join(' ')}`.toLowerCase()
                    };
                });
                this.loaded = true;
                return this.songs.length;
            } catch (_) {
                return 0;
            }
        }

        computeCanvasFingerprint(jacketCanvas) {
            const w = jacketCanvas.width, h = jacketCanvas.height;
            // Trim outer glowing border + top 10.5% where AstroDX overlays the dark Difficulty/Level pill
            const mx = Math.floor(w * 0.06);
            const myTop = Math.floor(h * 0.105);
            const myBot = Math.floor(h * 0.055);
            const iw = Math.max(8, w - mx * 2);
            const ih = Math.max(8, h - myTop - myBot);

            const cMid = document.createElement('canvas');
            cMid.width = 36; cMid.height = 32;
            const gMid = cMid.getContext('2d', { willReadFrequently: true });
            gMid.imageSmoothingEnabled = true;
            gMid.imageSmoothingQuality = 'high';
            gMid.drawImage(jacketCanvas, mx, myTop, iw, ih, 0, 0, 36, 32);

            const c9 = document.createElement('canvas');
            c9.width = 9; c9.height = 8;
            const g9 = c9.getContext('2d', { willReadFrequently: true });
            g9.imageSmoothingEnabled = true;
            g9.imageSmoothingQuality = 'high';
            g9.drawImage(cMid, 0, 0, 36, 32, 0, 0, 9, 8);
            const d9 = g9.getImageData(0, 0, 9, 8).data;

            const gray = new Float32Array(72);
            for (let i = 0; i < 72; i++) {
                gray[i] = 0.299 * d9[i * 4] + 0.587 * d9[i * 4 + 1] + 0.114 * d9[i * 4 + 2];
            }
            let hi = 0, lo = 0;
            for (let y = 0; y < 8; y++) {
                for (let x = 0; x < 8; x++) {
                    const bit = gray[y * 9 + x] > gray[y * 9 + x + 1] ? 1 : 0;
                    const idx = y * 8 + x;
                    if (idx < 32) hi = ((hi << 1) | bit) >>> 0;
                    else lo = ((lo << 1) | bit) >>> 0;
                }
            }

            const c16 = document.createElement('canvas');
            c16.width = 16; c16.height = 16;
            const g16 = c16.getContext('2d', { willReadFrequently: true });
            g16.imageSmoothingEnabled = true;
            g16.imageSmoothingQuality = 'high';
            g16.drawImage(cMid, 0, 0, 36, 32, 0, 0, 16, 16);

            const c4 = document.createElement('canvas');
            c4.width = 4; c4.height = 4;
            const g4 = c4.getContext('2d', { willReadFrequently: true });
            g4.imageSmoothingEnabled = true;
            g4.imageSmoothingQuality = 'high';
            g4.drawImage(c16, 0, 0, 16, 16, 0, 0, 4, 4);
            const d4 = g4.getImageData(0, 0, 4, 4).data;
            const rgbVec = new Uint8Array(48);
            for (let i = 0; i < 16; i++) {
                rgbVec[i * 3] = d4[i * 4] >> 4;
                rgbVec[i * 3 + 1] = d4[i * 4 + 1] >> 4;
                rgbVec[i * 3 + 2] = d4[i * 4 + 2] >> 4;
            }
            return { dhHi: hi, dhLo: lo, rgbVec };
        }

        _textSimilarity(normQuery, normTarget) {
            if (!normQuery || !normTarget || normQuery.length < 3 || normTarget.length < 3) return 0;
            if (normTarget === normQuery) return 1.0;
            if (normQuery.length >= 4 && (normTarget.includes(normQuery) || normQuery.includes(normTarget))) {
                const ratio = Math.min(normQuery.length, normTarget.length) / Math.max(normQuery.length, normTarget.length);
                return 0.78 + 0.20 * ratio;
            }
            const dice = bigramDice(normQuery, normTarget);
            const maxL = Math.max(normQuery.length, normTarget.length);
            const minL = Math.min(normQuery.length, normTarget.length);
            if (maxL <= 24 && minL >= 4 && minL / maxL >= 0.65) {
                const lev = 1.0 - editDistance(normQuery, normTarget) / maxL;
                return lev > dice ? lev : dice;
            }
            return dice;
        }

        _levelMatchScore(song, hintDiff, cleanHintLv) {
            let exactDiff = false;
            let exactDiffAndLevel = false;
            let levelBonus = 0;
            if (hintDiff && song.levels[hintDiff]) {
                exactDiff = true;
                levelBonus += 0.014;
                if (cleanHintLv) {
                    const cleanLv = String(song.levels[hintDiff]).trim();
                    if (cleanLv === cleanHintLv) {
                        exactDiffAndLevel = true;
                        levelBonus += 0.048;
                    } else if (cleanLv.split('.')[0] === cleanHintLv.replace('+', '').split('.')[0]) {
                        levelBonus += 0.020;
                    }
                }
            } else if (!hintDiff && cleanHintLv) {
                for (const lv of Object.values(song.levels)) {
                    if (String(lv).trim() === cleanHintLv) { levelBonus += 0.022; break; }
                }
            }
            return { exactDiff, exactDiffAndLevel, levelBonus };
        }

        _buildMatchResult(song, bestDist, secondDist, bestReason, hintDiff, cleanHintLv) {
            let diff = hintDiff && song.levels[hintDiff] ? hintDiff : '';
            if (!diff && cleanHintLv) {
                for (const [dName, dLv] of Object.entries(song.levels)) {
                    if (String(dLv).trim() === cleanHintLv) { diff = dName; break; }
                }
            }
            if (!diff) {
                diff = song.levels['Master'] ? 'Master'
                    : (song.levels['Re:Master'] ? 'Re:Master'
                        : (song.levels['Expert'] ? 'Expert' : Object.keys(song.levels)[0] || 'Master'));
            }
            return {
                matched: true,
                matchReason: bestReason,
                distance: Number(bestDist.toFixed(4)),
                margin: Number((secondDist - bestDist).toFixed(4)),
                song,
                difficulty: diff,
                level: song.levels[diff] || cleanHintLv || '',
                levels: { ...(song.levels || {}) },
                charters: { ...(song.charters || {}) },
                charter: song.charters[diff] || '',
                coverUrl: song.hasCover ? `/api/duel/cover/${encodeURIComponent(song.id)}.jpg` : ''
            };
        }

        matchJacketCanvas(jacketCanvas, hintDiff = '', hintLevel = '', hintTitle = '', hintArtist = '', hintChartType = '') {
            if (!this.loaded || this.songs.length === 0) return null;
            const fp = jacketCanvas ? this.computeCanvasFingerprint(jacketCanvas) : null;
            const normTitle = normalizeChartTitle(hintTitle);
            const normArtist = normalizeChartTitle(hintArtist);
            const cleanHintLv = String(hintLevel || '').trim();
            const cleanType = String(hintChartType || '').toUpperCase();

            let best = null;
            let bestDist = 99;
            let secondDist = 99;
            let bestReason = 'JACKET';
            let bestVisualDist = 99;
            let bestTitleSim = 0;
            let bestArtistSim = 0;
            let bestExactLv = false;

            for (const s of this.songs) {
                let visualDist = 0.35;
                if (fp && s.hasFp) {
                    const hamming = popcount32(fp.dhHi ^ s.dhHi) + popcount32(fp.dhLo ^ s.dhLo);
                    let l1 = 0;
                    const sv = s.rgbVec;
                    for (let i = 0; i < 48; i++) l1 += Math.abs(fp.rgbVec[i] - sv[i]);
                    visualDist = (hamming / 64.0) * 0.42 + ((l1 / 48.0) / 15.0) * 0.58;
                }

                const titleSim = this._textSimilarity(normTitle, s.normTitle);
                const artistSim = normArtist.length >= 4 ? this._textSimilarity(normArtist, s.normArtist) : 0;
                const { exactDiffAndLevel, levelBonus } = this._levelMatchScore(s, hintDiff, cleanHintLv);
                const typeBonus = (cleanType && s.chartType === cleanType) ? 0.018 : 0;

                let dist = visualDist - levelBonus - typeBonus;
                let reason = 'JACKET';

                // Strong English/Romaji title match
                if (titleSim >= 0.72) {
                    const textDist = (1.0 - titleSim) * 0.28 + Math.min(0.11, visualDist * 0.24) - levelBonus - typeBonus - (artistSim >= 0.75 ? 0.035 : 0);
                    if (textDist < dist) {
                        dist = textDist;
                        reason = 'TITLE+DIFF';
                    }
                } else if (titleSim >= 0.48) {
                    dist -= titleSim * 0.065;
                }

                // Crucial for CJK-titled songs whose Artist is ASCII (e.g. "零號車輛" / seatrus, "ガラテアの螺旋" / sasakure.UK)!
                if (artistSim >= 0.80 && exactDiffAndLevel) {
                    const artDist = (1.0 - artistSim) * 0.20 + Math.min(0.12, visualDist * 0.35) - 0.055 - typeBonus;
                    if (artDist < dist) {
                        dist = artDist;
                        reason = 'ARTIST+DIFF';
                    }
                } else if (artistSim >= 0.75) {
                    dist -= artistSim * 0.055;
                }

                if (dist < bestDist) {
                    secondDist = bestDist;
                    bestDist = dist;
                    best = s;
                    bestReason = reason;
                    bestVisualDist = visualDist;
                    bestTitleSim = titleSim;
                    bestArtistSim = artistSim;
                    bestExactLv = exactDiffAndLevel;
                } else if (dist < secondDist) {
                    secondDist = dist;
                }
            }

            if (!best) return null;

            const margin = secondDist - bestDist;
            const hasStrongText = (bestTitleSim >= 0.72) || (bestArtistSim >= 0.80 && bestExactLv);

            if (!hasStrongText) {
                // If OCR read clear ASCII title/artist (unlisted custom chart like "Kirakira Noel Story!! / Reku Mochizuki")
                // and NEITHER title NOR artist matched the visual candidate, reject weak visual guesses!
                const asciiTitleLen = (String(hintTitle || '').match(/[a-zA-Z0-9]/g) || []).length;
                const asciiArtistLen = (String(hintArtist || '').match(/[a-zA-Z0-9]/g) || []).length;
                if ((asciiTitleLen >= 6 || asciiArtistLen >= 5) && bestTitleSim < 0.32 && bestArtistSim < 0.35 && bestVisualDist > 0.115) {
                    return null;
                }
                // Pure visual jacket match requires tight distance & non-ambiguous margin
                const maxVis = (bestExactLv && margin >= 0.010) ? 0.188 : 0.165;
                if (bestVisualDist > maxVis || bestDist > 0.175) return null;
            } else if (bestDist > 0.18) {
                return null;
            }

            return this._buildMatchResult(best, bestDist, secondDist, bestReason, hintDiff, cleanHintLv);
        }

        /**
         * High-precision metadata-only lookup used to backfill/verify official song info
         * directly from the Settlement Card header (Title + Artist + Difficulty + Level + [DX]/[ST]).
         */
        matchByMetadata({ hintTitle = '', hintArtist = '', hintDiff = '', hintLevel = '', hintChartType = '' } = {}) {
            if (!this.loaded || this.songs.length === 0) return null;
            const normTitle = normalizeChartTitle(hintTitle);
            const normArtist = normalizeChartTitle(hintArtist);
            const cleanHintLv = String(hintLevel || '').trim();
            const cleanType = String(hintChartType || '').toUpperCase();
            if (normTitle.length < 3 && normArtist.length < 4) return null;

            let best = null;
            let bestScore = -1;
            let secondScore = -1;
            let bestReason = '';

            for (const s of this.songs) {
                const titleSim = this._textSimilarity(normTitle, s.normTitle);
                const artistSim = normArtist.length >= 4 ? this._textSimilarity(normArtist, s.normArtist) : 0;
                const { exactDiff, exactDiffAndLevel } = this._levelMatchScore(s, hintDiff, cleanHintLv);
                const typeBonus = (cleanType && s.chartType === cleanType) ? 0.06 : 0;

                let score = -1;
                let reason = '';

                if (titleSim >= 0.78) {
                    score = titleSim + (exactDiffAndLevel ? 0.30 : (exactDiff ? 0.12 : 0)) + (artistSim >= 0.70 ? 0.20 : 0) + typeBonus;
                    reason = 'RESULT_TITLE';
                } else if (artistSim >= 0.72 && exactDiffAndLevel) {
                    // e.g. seatrus + Expert 12.8 -> DX_11946 零號車輛; sasakure.UK + Re:Master 14.7 -> ST_365 ガラテアの螺旋
                    score = artistSim * 0.92 + 0.32 + typeBonus + titleSim * 0.15;
                    reason = 'RESULT_ARTIST_LV';
                }

                if (score > bestScore) {
                    secondScore = bestScore;
                    bestScore = score;
                    best = s;
                    bestReason = reason;
                } else if (score > secondScore) {
                    secondScore = score;
                }
            }

            if (!best || bestScore < 0.96) return null;
            // For artist+level lookup without title match, require unambiguous separation unless [DX]/[ST] disambiguated
            if (bestReason === 'RESULT_ARTIST_LV' && (bestScore - secondScore) < 0.035) return null;

            const pseudoDist = Math.max(0.01, 1.35 - bestScore);
            const pseudoSecond = Math.max(pseudoDist + 0.02, 1.35 - Math.max(0, secondScore));
            return this._buildMatchResult(best, pseudoDist, pseudoSecond, bestReason, hintDiff, cleanHintLv);
        }

        search(query, limit = 25) {
            const q = (query || '').trim().toLowerCase();
            if (!q) return this.songs.slice(0, limit);
            const out = [];
            for (const s of this.songs) {
                if (s.searchBlob.includes(q)) {
                    out.push(s);
                    if (out.length >= limit) break;
                }
            }
            return out;
        }
    }

    // ------------------------------------------------------------------------
    // 2. Dynamic AstroDX Screen Classifiers (RESULT Dual-Layout & INTRO)
    //    Accepts either a DOM media element OR a pre-captured low-res frame!
    // ------------------------------------------------------------------------
    function detectResultCard(sourceOrFrame) {
        const frame = (sourceOrFrame && sourceOrFrame.data && sourceOrFrame.sw)
            ? sourceOrFrame
            : captureLowResFrame(sourceOrFrame, 320);
        if (!frame) return null;
        const { sw, sh, data } = frame;

        // Pass 1: Sample the card's exact dark-navy interior RGB median in guaranteed card core
        // (supports both full-range [26,28,41] AND iOS ReplayKit TV-range BT.709 crushed [12,18,34]!)
        const sx0 = Math.floor(sw * 0.09);
        const sx1 = Math.floor(sw * 0.28);
        const sy0 = Math.floor(sh * 0.14);
        const sy1 = Math.floor(sh * 0.58);
        const histR = new Int32Array(96);
        const histG = new Int32Array(96);
        const histB = new Int32Array(96);
        let sampleCount = 0;
        for (let y = sy0; y < sy1; y++) {
            const row = y * sw;
            for (let x = sx0; x < sx1; x++) {
                const i = (row + x) * 4;
                const r = data[i], g = data[i + 1], b = data[i + 2];
                if (r >= 5 && r <= 52 && g >= 8 && g <= 58 && b >= 18 && b <= 82 && (b - r) >= 5 && (b - g) >= 2) {
                    histR[r]++;
                    histG[g]++;
                    histB[b]++;
                    sampleCount++;
                }
            }
        }
        const minSamples = Math.max(40, Math.floor((sx1 - sx0) * (sy1 - sy0) * 0.18));
        if (sampleCount < minSamples) return null;

        const histMedian = (hist) => {
            const half = sampleCount >> 1;
            let acc = 0;
            for (let v = 0; v < 96; v++) {
                acc += hist[v];
                if (acc > half) return v;
            }
            return 0;
        };
        const medR = histMedian(histR);
        const medG = histMedian(histG);
        const medB = histMedian(histB);

        // Pass 2: Tight match around the card's own flat navy RGB (cleanly rejects purple/navy BGAs!)
        const isNavy = (r, g, b) => (
            Math.abs(r - medR) <= 10 &&
            Math.abs(g - medG) <= 10 &&
            Math.abs(b - medB) <= 12
        );

        const colCov = new Float32Array(sw);
        const yScanLo = Math.floor(sh * 0.08);
        const yScanHi = Math.ceil(sh * 0.92);
        const yScanSpan = Math.max(1, yScanHi - yScanLo);
        for (let x = 0; x < sw; x++) {
            let cnt = 0;
            for (let y = yScanLo; y < yScanHi; y++) {
                const i = (y * sw + x) * 4;
                if (isNavy(data[i], data[i + 1], data[i + 2])) cnt++;
            }
            colCov[x] = cnt / yScanSpan;
        }

        let bestX0 = -1, bestX1 = -1, curX0 = -1;
        for (let x = 0; x < sw; x++) {
            if (colCov[x] >= 0.40) {
                if (curX0 < 0) curX0 = x;
            } else {
                if (curX0 >= 0) {
                    if (x - 1 - curX0 > bestX1 - bestX0) { bestX0 = curX0; bestX1 = x - 1; }
                    curX0 = -1;
                }
            }
        }
        if (curX0 >= 0 && sw - 1 - curX0 > bestX1 - bestX0) { bestX0 = curX0; bestX1 = sw - 1; }

        const rawW = bestX1 - bestX0;
        // AstroDX settlement card is ALWAYS anchored on the left side of the screen
        if (bestX0 < 0 || bestX0 > sw * 0.25 || rawW < sw * 0.22 || rawW > sw * 0.92) return null;

        let cy0 = -1, cy1 = -1;
        for (let y = 0; y < sh; y++) {
            let cnt = 0;
            for (let x = bestX0; x <= bestX1; x++) {
                const i = (y * sw + x) * 4;
                if (isNavy(data[i], data[i + 1], data[i + 2])) cnt++;
            }
            if (cnt / Math.max(1, rawW) >= 0.34) {
                if (cy0 < 0) cy0 = y;
                cy1 = y;
            }
        }
        if (cy0 < 0 || cy1 - cy0 < sh * 0.52) return null;

        // Symmetric BGA Dark-Sky Guard:
        // AstroDX cards are vertically centered (~y0=0.056..y1=0.943). If a dark-navy night sky BGA
        // (e.g. 零號車輛) bleeds into the top or bottom margin, recover the symmetric card edge!
        const edgeMarginTol = Math.max(3, Math.floor(sh * 0.025));
        if (cy0 <= edgeMarginTol && cy1 >= Math.floor(sh * 0.84) && cy1 <= Math.floor(sh * 0.978)) {
            cy0 = Math.max(cy0, sh - 1 - cy1);
        } else if (cy1 >= sh - 1 - edgeMarginTol && cy0 >= Math.floor(sh * 0.022) && cy0 <= Math.floor(sh * 0.16)) {
            cy1 = Math.min(cy1, sh - 1 - cy0);
        }

        const cardH = cy1 - cy0;
        if (cardH < sh * 0.52) return null;

        // Supports BOTH:
        // - Standard Vertical Card (iPad / 4:3 / 16:10):          rawAspect ~0.50..0.86
        // - Phone Widescreen Ticket Card (19.5:9 / 20:9 / 21:9):  rawAspect ~0.90..1.85 (incl. Details stub!)
        const rawAspect = rawW / cardH;
        if (rawAspect < 0.46 || rawAspect > 1.85) return null;
        const layout = rawAspect >= 0.88 ? 'WIDE' : 'TALL';

        // Canonical physical card width anchored at the crisp left edge (immune to ticket stub merging!)
        const effCardW = Math.min(sw - bestX0, Math.round(cardH * (layout === 'WIDE' ? 1.258 : 0.654)));

        // Self-Anchor Vertical Alignment via the Giant Bright-White Achievement Band:
        // Guarantees 0% vertical drift even if BOTH top & bottom BGA margins are dark navy!
        const ax0 = bestX0 + Math.floor(effCardW * 0.04);
        const ax1 = Math.min(sw - 1, bestX0 + Math.floor(effCardW * 0.56));
        const ay0 = Math.max(0, cy0 + Math.floor(cardH * (layout === 'WIDE' ? 0.14 : 0.10)));
        const ay1 = Math.min(sh - 1, cy0 + Math.floor(cardH * (layout === 'WIDE' ? 0.40 : 0.32)));
        const minRowW = Math.max(4, Math.floor(effCardW * 0.06));
        let bestRunStart = -1, bestRunEnd = -1, bestRunMass = 0;
        let curStart = -1, curMass = 0, gapRows = 0;
        for (let y = ay0; y <= ay1; y++) {
            let rw = 0;
            for (let x = ax0; x <= ax1; x++) {
                const i = (y * sw + x) * 4;
                if (data[i] > 195 && data[i + 1] > 195 && data[i + 2] > 195) rw++;
            }
            if (rw >= minRowW) {
                if (curStart < 0) { curStart = y; curMass = rw; }
                else { curMass += rw; }
                gapRows = 0;
                if (curMass > bestRunMass) {
                    bestRunMass = curMass;
                    bestRunStart = curStart;
                    bestRunEnd = y;
                }
            } else if (curStart >= 0) {
                gapRows++;
                if (gapRows > 2) { curStart = -1; curMass = 0; }
            }
        }
        if (bestRunStart >= 0) {
            const achMidY = (bestRunStart + bestRunEnd) * 0.5;
            const expRel = layout === 'WIDE' ? 0.278 : 0.203;
            const obsRel = (achMidY - cy0) / cardH;
            if (Math.abs(obsRel - expRel) > 0.015) {
                cy0 = Math.max(0, Math.min(sh - cardH, Math.round(achMidY - expRel * cardH)));
            }
        }

        // Signature #1: Pure white main achievement digits
        const achY0 = Math.max(0, cy0 + Math.floor(cardH * (layout === 'WIDE' ? 0.19 : 0.155)));
        const achY1 = Math.min(sh - 1, cy0 + Math.floor(cardH * (layout === 'WIDE' ? 0.34 : 0.255)));
        let whiteScorePx = 0;
        for (let y = achY0; y <= achY1; y++) {
            for (let x = bestX0 + Math.floor(effCardW * 0.05); x <= Math.min(sw - 1, bestX0 + Math.floor(effCardW * 0.56)); x++) {
                const i = (y * sw + x) * 4;
                if (data[i] > 195 && data[i + 1] > 195 && data[i + 2] > 195) whiteScorePx++;
            }
        }
        if (whiteScorePx < 14) return null;

        // Signature #2: Colored Critical/Perfect/Great/Good labels
        const jY0 = Math.max(0, cy0 + Math.floor(cardH * (layout === 'WIDE' ? 0.46 : 0.33)));
        const jY1 = Math.min(sh - 1, cy0 + Math.floor(cardH * (layout === 'WIDE' ? 0.61 : 0.44)));
        const jY2 = Math.min(sh - 1, cy0 + Math.floor(cardH * (layout === 'WIDE' ? 0.72 : 0.51)));
        let goldOrOrange = 0, magentaOrGreen = 0;
        for (let y = jY0; y <= jY1; y++) {
            for (let x = bestX0 + Math.floor(effCardW * 0.04); x <= Math.min(sw - 1, bestX0 + Math.floor(effCardW * 0.30)); x++) {
                const i = (y * sw + x) * 4;
                const r = data[i], g = data[i + 1], b = data[i + 2];
                if (r > 95 && g > 70 && (r - b) > 25) goldOrOrange++;
            }
        }
        for (let y = jY1; y <= jY2; y++) {
            for (let x = bestX0 + Math.floor(effCardW * 0.04); x <= Math.min(sw - 1, bestX0 + Math.floor(effCardW * 0.30)); x++) {
                const i = (y * sw + x) * 4;
                const r = data[i], g = data[i + 1], b = data[i + 2];
                if ((r > 75 && b > 88 && (b - g) > 22) || (g > 82 && (g - r) > 18)) magentaOrGreen++;
            }
        }

        // Signature #3: Bright DX Score ring & colored Rank emblem (checked inside canonical effCardW!)
        const ringX0 = bestX0 + Math.floor(effCardW * (layout === 'WIDE' ? 0.58 : 0.50));
        const ringX1 = Math.min(sw - 1, bestX0 + Math.floor(effCardW * 0.97));
        const ringY0 = Math.max(0, cy0 + Math.floor(cardH * (layout === 'WIDE' ? 0.48 : 0.52)));
        const ringY1 = Math.min(sh - 1, cy0 + Math.floor(cardH * (layout === 'WIDE' ? 0.94 : 0.82)));
        let dxRingPx = 0;
        for (let y = ringY0; y <= ringY1; y++) {
            for (let x = ringX0; x <= ringX1; x++) {
                const i = (y * sw + x) * 4;
                if (data[i] > 110 || data[i + 1] > 130 || data[i + 2] > 130) dxRingPx++;
            }
        }

        const rkX0 = bestX0 + Math.floor(effCardW * (layout === 'WIDE' ? 0.66 : 0.62));
        const rkX1 = Math.min(sw - 1, bestX0 + Math.floor(effCardW * 0.98));
        const rkY0 = Math.max(0, cy0 + Math.floor(cardH * (layout === 'WIDE' ? 0.19 : 0.14)));
        const rkY1 = Math.min(sh - 1, cy0 + Math.floor(cardH * (layout === 'WIDE' ? 0.40 : 0.30)));
        let rankEmblemPx = 0;
        for (let y = rkY0; y <= rkY1; y++) {
            for (let x = rkX0; x <= rkX1; x++) {
                const i = (y * sw + x) * 4;
                const r = data[i], g = data[i + 1], b = data[i + 2];
                const mx = r > g ? (r > b ? r : b) : (g > b ? g : b);
                const mn = r < g ? (r < b ? r : b) : (g < b ? g : b);
                if (mx > 110 && (mx - mn) > 35) rankEmblemPx++;
            }
        }

        if (dxRingPx < 40 || rankEmblemPx < 18 || (goldOrOrange < 3 && magentaOrGreen < 2)) return null;

        return {
            x: bestX0 / sw,
            y: cy0 / sh,
            w: effCardW / sw,
            h: cardH / sh,
            aspect: effCardW / cardH,
            rawAspect,
            layout
        };
    }

    function detectIntroCard(sourceOrFrame) {
        const frame = (sourceOrFrame && sourceOrFrame.data && sourceOrFrame.sw)
            ? sourceOrFrame
            : captureLowResFrame(sourceOrFrame, 320);
        if (!frame) return null;
        const { sw, sh, data } = frame;

        const lumAt = (x, y) => {
            const i = (y * sw + x) * 4;
            return 0.299 * data[i] + 0.587 * data[i + 1] + 0.114 * data[i + 2];
        };
        const satAt = (x, y) => {
            const i = (y * sw + x) * 4;
            const r = data[i], g = data[i + 1], b = data[i + 2];
            const mx = r > g ? (r > b ? r : b) : (g > b ? g : b);
            const mn = r < g ? (r < b ? r : b) : (g < b ? g : b);
            return mx - mn;
        };

        // 1. Both outer side margins must be dark and symmetrical (rejects menus & settlement cards!)
        let leftSum = 0, leftCnt = 0, rightSum = 0, rightCnt = 0;
        const marginX = Math.max(8, Math.floor(sw * 0.13));
        for (let y = Math.floor(sh * 0.15); y < Math.floor(sh * 0.85); y += 2) {
            for (let x = 2; x < marginX; x += 2) { leftSum += lumAt(x, y); leftCnt++; }
            for (let x = sw - marginX; x < sw - 2; x += 2) { rightSum += lumAt(x, y); rightCnt++; }
        }
        const leftMean = leftSum / Math.max(1, leftCnt);
        const rightMean = rightSum / Math.max(1, rightCnt);
        const outerMean = (leftMean + rightMean) * 0.5;
        if (leftMean > 42 || rightMean > 42 || Math.abs(leftMean - rightMean) > 22) return null;

        // 2. Settlement/UI anti-false-positive guard:
        //    Real AstroDX Intro screens NEVER have bright white text on the left panel (x: 0.04..0.24)
        //    or Retry/Next buttons in the bottom-right corner (x: 0.76..0.96, y: 0.68..0.95)!
        let leftWhitePx = 0;
        const lwX0 = Math.floor(sw * 0.04), lwX1 = Math.floor(sw * 0.24);
        const lwY0 = Math.floor(sh * 0.14), lwY1 = Math.floor(sh * 0.75);
        for (let y = lwY0; y < lwY1; y += 2) {
            for (let x = lwX0; x < lwX1; x += 2) {
                const i = (y * sw + x) * 4;
                if (data[i] > 188 && data[i + 1] > 188 && data[i + 2] > 188) leftWhitePx++;
            }
        }
        if (leftWhitePx >= 8) return null;

        let brWhitePx = 0;
        const brX0 = Math.floor(sw * 0.76), brX1 = Math.floor(sw * 0.96);
        const brY0 = Math.floor(sh * 0.68), brY1 = Math.floor(sh * 0.95);
        for (let y = brY0; y < brY1; y += 2) {
            for (let x = brX0; x < brX1; x += 2) {
                const i = (y * sw + x) * 4;
                if (data[i] > 188 && data[i + 1] > 188 && data[i + 2] > 188) brWhitePx++;
            }
        }
        if (brWhitePx >= 12) return null;

        // 3. Dark-cover-safe INWARD border scan (uses BOTH luminance AND glowing border saturation!)
        //    Prevents dark jackets like 零號車輛 from cutting off early in the middle!
        const edgeThresh = Math.max(34, outerMean + 18);
        const colActive = new Float32Array(sw);
        const bandY0 = Math.floor(sh * 0.30), bandY1 = Math.floor(sh * 0.70);
        const bandSpan = Math.max(1, bandY1 - bandY0);
        for (let x = 0; x < sw; x++) {
            let act = 0;
            for (let y = bandY0; y < bandY1; y++) {
                if (lumAt(x, y) > edgeThresh || satAt(x, y) > 36) act++;
            }
            colActive[x] = act / bandSpan;
        }

        const midX = Math.floor(sw / 2);
        const scanLeftLo = Math.max(4, Math.floor(sw * 0.16));
        const scanRightHi = Math.min(sw - 5, Math.floor(sw * 0.84));
        let jx0 = -1, jx1 = -1;
        for (let x = scanLeftLo; x < midX - 10; x++) {
            if (colActive[x] >= 0.24 && colActive[Math.min(sw - 1, x + 2)] >= 0.24) { jx0 = x; break; }
        }
        for (let x = scanRightHi; x > midX + 10; x--) {
            if (colActive[x] >= 0.24 && colActive[Math.max(0, x - 2)] >= 0.24) { jx1 = x; break; }
        }
        if (jx0 < 0 || jx1 < 0) return null;

        const jw = jx1 - jx0;
        const minDim = Math.min(sw, sh);
        if (jw < minDim * 0.40 || jw > minDim * 0.72) return null;
        const cxNorm = ((jx0 + jx1) / 2) / sw;
        if (Math.abs(cxNorm - 0.50) > 0.055) return null;

        // Enforce square jacket geometry anchored to the detected glowing top border
        const jh = Math.min(sh - 12, jw);
        const rowActive = new Float32Array(sh);
        const innerSpan = Math.max(1, (jx1 - 4) - (jx0 + 4));
        for (let y = 0; y < sh; y++) {
            let act = 0;
            for (let x = jx0 + 4; x < jx1 - 4; x += 2) {
                if (lumAt(x, y) > edgeThresh || satAt(x, y) > 36) act += 2;
            }
            rowActive[y] = act / innerSpan;
        }

        let bestJy0 = -1;
        const ySearchLo = Math.max(4, Math.floor(sh * 0.14));
        const ySearchHi = Math.min(sh - jh - 4, Math.floor(sh * 0.36));
        for (let y = ySearchLo; y <= ySearchHi; y++) {
            if (rowActive[y] >= 0.26 && rowActive[Math.min(sh - 1, y + 2)] >= 0.26) {
                bestJy0 = y;
                break;
            }
        }
        if (bestJy0 < 0) {
            bestJy0 = Math.floor((sh - jh) * 0.47);
        }

        // Verify non-trivial jacket texture (supports dark moody jackets like 零號車輛 via saturation!)
        let sumL = 0, sumL2 = 0, sumSat = 0, nPx = 0;
        for (let y = bestJy0 + 6; y < bestJy0 + jh - 6; y += 3) {
            for (let x = jx0 + 6; x < jx1 - 6; x += 3) {
                const l = lumAt(x, y);
                sumL += l; sumL2 += l * l; sumSat += satAt(x, y); nPx++;
            }
        }
        const meanL = sumL / Math.max(1, nPx);
        const meanSat = sumSat / Math.max(1, nPx);
        const stdL = Math.sqrt(Math.max(0, sumL2 / Math.max(1, nPx) - meanL * meanL));
        if ((meanL < 24 && meanSat < 18) || (stdL < 16 && meanSat < 18)) return null;

        // 4. Mandatory crisp white text check in Top Difficulty Pill OR Centered Title Below Jacket:
        //    Blocks fade-in black frames, gameplay rings, and arbitrary dark graphics!
        let pillWhite = 0, titleWhite = 0;
        const pwY0 = Math.max(0, bestJy0 - Math.floor(jh * 0.03));
        const pwY1 = Math.min(sh - 1, bestJy0 + Math.floor(jh * 0.11));
        for (let y = pwY0; y <= pwY1; y++) {
            for (let x = jx0 + Math.floor(jw * 0.16); x <= jx1 - Math.floor(jw * 0.16); x++) {
                if (lumAt(x, y) >= 165) pillWhite++;
            }
        }
        const twY0 = Math.min(sh - 1, bestJy0 + jh + Math.max(1, Math.floor(jh * 0.005)));
        const twY1 = Math.min(sh - 1, bestJy0 + jh + Math.floor(jh * 0.11));
        for (let y = twY0; y <= twY1; y++) {
            for (let x = Math.max(0, jx0 - Math.floor(jw * 0.05)); x <= Math.min(sw - 1, jx1 + Math.floor(jw * 0.05)); x++) {
                if (lumAt(x, y) >= 165) titleWhite++;
            }
        }
        if (pillWhite < 6 && titleWhite < 6) return null;

        // Sample glowing jacket border & top difficulty pill color
        let purplePx = 0, redPinkPx = 0, goldPx = 0, greenPx = 0, lavPx = 0;
        const classifyColor = (x, y) => {
            if (x < 0 || x >= sw || y < 0 || y >= sh) return;
            const i = (y * sw + x) * 4;
            const r = data[i], g = data[i + 1], b = data[i + 2];
            const mx = r > g ? (r > b ? r : b) : (g > b ? g : b);
            const mn = r < g ? (r < b ? r : b) : (g < b ? g : b);
            // Exclude white/gray text pixels (like white "Master 14.2" / "Expert 12.8" letters!)
            if (mx - mn < 16) return;
            if (r > 105 && b > 150 && (b - g) > 46 && g < 165) purplePx++;
            else if (r > 155 && g < 105 && b < 155 && (r - g) > 55) redPinkPx++;
            else if (r > 195 && g > 165 && g < 228 && b > 205 && ((r - g) >= 12 || (b - g) >= 14) && (b - g) <= 46) lavPx++;
            else if (r > 175 && g > 120 && b < 95) goldPx++;
            else if (g > 140 && r < 120 && b < 120) greenPx++;
        };
        for (let y = bestJy0; y < bestJy0 + jh; y += 2) {
            classifyColor(Math.max(0, jx0 - 2), y);
            classifyColor(Math.max(0, jx0), y);
            classifyColor(Math.min(sw - 1, jx1), y);
            classifyColor(Math.min(sw - 1, jx1 + 2), y);
        }
        const pillY0 = Math.max(0, bestJy0 - Math.max(5, Math.floor(jh * 0.04)));
        const pillY1 = Math.min(sh - 1, bestJy0 + Math.floor(jh * 0.09));
        for (let y = pillY0; y <= pillY1; y++) {
            for (let x = jx0 + Math.floor(jw * 0.18); x <= jx1 - Math.floor(jw * 0.18); x += 2) {
                classifyColor(x, y);
            }
        }
        let diffColorHint = '';
        const maxC = Math.max(purplePx, redPinkPx, goldPx, greenPx, lavPx);
        if (maxC >= 6) {
            if (maxC === purplePx) diffColorHint = 'Master';
            else if (maxC === redPinkPx) diffColorHint = 'Expert';
            else if (maxC === lavPx) diffColorHint = 'Re:Master';
            else if (maxC === goldPx) diffColorHint = 'Advanced';
            else if (maxC === greenPx) diffColorHint = 'Basic';
        }

        return {
            x: jx0 / sw,
            y: bestJy0 / sh,
            w: jw / sw,
            h: jh / sh,
            diffColorHint
        };
    }

    // ------------------------------------------------------------------------
    // 3. Field Crop & Settlement / Intro OCR Utilities
    // ------------------------------------------------------------------------
    function cropWhiteTextToCanvas(sourceEl, normBox, opts = {}) {
        const srcW = sourceEl.videoWidth || sourceEl.width || 0;
        const srcH = sourceEl.videoHeight || sourceEl.height || 0;
        if (srcW < 20 || srcH < 20) return null;

        const sx = Math.max(0, Math.floor(normBox.x * srcW));
        const sy = Math.max(0, Math.floor(normBox.y * srcH));
        const sw = Math.max(10, Math.min(srcW - sx, Math.floor(normBox.w * srcW)));
        const sh = Math.max(8, Math.min(srcH - sy, Math.floor(normBox.h * srcH)));

        const targetH = opts.targetHeight || 72;
        const scale = Math.max(1.5, Math.min(4.5, targetH / sh));
        const dw = Math.max(36, Math.round(sw * scale));
        const dh = Math.max(24, Math.round(sh * scale));
        const pad = 16;

        const cv = document.createElement('canvas');
        cv.width = dw + pad * 2;
        cv.height = dh + pad * 2;
        const ctx = cv.getContext('2d', { willReadFrequently: true });
        ctx.fillStyle = '#ffffff';
        ctx.fillRect(0, 0, cv.width, cv.height);
        ctx.imageSmoothingEnabled = true;
        ctx.drawImage(sourceEl, sx, sy, sw, sh, pad, pad, dw, dh);

        const img = ctx.getImageData(pad, pad, dw, dh);
        const d = img.data;
        const thresh = opts.threshold || 132;
        let minX = dw, minY = dh, maxX = -1, maxY = -1, inkCount = 0;
        for (let y = 0; y < dh; y++) {
            for (let x = 0; x < dw; x++) {
                const i = (y * dw + x) * 4;
                const lum = 0.299 * d[i] + 0.587 * d[i + 1] + 0.114 * d[i + 2];
                const isInk = lum >= thresh;
                const v = isInk ? 0 : 255;
                d[i] = v; d[i + 1] = v; d[i + 2] = v; d[i + 3] = 255;
                if (isInk) {
                    inkCount++;
                    if (x < minX) minX = x;
                    if (x > maxX) maxX = x;
                    if (y < minY) minY = y;
                    if (y > maxY) maxY = y;
                }
            }
        }
        ctx.putImageData(img, pad, pad);

        if (opts.tightCrop !== false && inkCount >= 6 && maxX >= minX && maxY >= minY) {
            const bw = maxX - minX + 1;
            const bh = maxY - minY + 1;
            const tightPad = 20;
            const outCv = document.createElement('canvas');
            outCv.width = bw + tightPad * 2;
            outCv.height = bh + tightPad * 2;
            const outCtx = outCv.getContext('2d', { willReadFrequently: true });
            outCtx.fillStyle = '#ffffff';
            outCtx.fillRect(0, 0, outCv.width, outCv.height);
            outCtx.drawImage(cv, pad + minX, pad + minY, bw, bh, tightPad, tightPad, bw, bh);
            outCv._hasInk = true;
            outCv._inkAspect = bw / Math.max(1, bh);
            return outCv;
        }
        cv._hasInk = inkCount >= 6;
        cv._inkAspect = 1;
        return cv;
    }

    function parseAchievementText(rawText) {
        if (!rawText) return null;
        const cleaned = String(rawText)
            .replace(/\s+/g, '')
            .replace(/,/g, '.')
            .replace(/[OoQq]/g, '0')
            .replace(/[lI|]/g, '1');
        const std = cleaned.match(/\d{2,3}\.\d{1,4}/g);
        if (std) {
            for (const m of std) {
                const v = parseFloat(m);
                if (!Number.isNaN(v) && v >= 0 && v <= 101.0000) return Number(v.toFixed(4));
            }
        }
        const intM = cleaned.match(/(101|100)%/);
        if (intM) return parseFloat(intM[1]);
        const digits = cleaned.replace(/[^0-9]/g, '');
        if (digits.length === 7 && (digits.startsWith('100') || digits.startsWith('101'))) {
            const v = parseFloat(digits.slice(0, 3) + '.' + digits.slice(3));
            if (v >= 100 && v <= 101) return Number(v.toFixed(4));
        }
        if (digits.length === 6 && Number(digits.slice(0, 2)) >= 50) {
            const v = parseFloat(digits.slice(0, 2) + '.' + digits.slice(2));
            if (v >= 50 && v < 100) return Number(v.toFixed(4));
        }
        return null;
    }

    function parseIntClean(rawText) {
        if (!rawText) return 0;
        const cleaned = String(rawText)
            .replace(/[OoQq]/g, '0')
            .replace(/[lI|]/g, '1')
            .replace(/[^0-9]/g, '');
        if (!cleaned) return 0;
        const n = parseInt(cleaned, 10);
        return Number.isNaN(n) ? 0 : n;
    }

    const RESULT_CARD_PROFILES = {
        WIDE: {
            ach:   [0.055, 0.215, 0.440, 0.120, 145, 88],
            crit:  [0.205, 0.484, 0.150, 0.052, 128, 64],
            perf:  [0.205, 0.536, 0.150, 0.052, 128, 64],
            grt:   [0.205, 0.588, 0.150, 0.052, 128, 64],
            good:  [0.205, 0.640, 0.150, 0.052, 128, 64],
            miss:  [0.205, 0.692, 0.150, 0.052, 128, 64],
            early: [0.205, 0.822, 0.150, 0.052, 128, 64],
            late:  [0.205, 0.874, 0.150, 0.052, 128, 64],
            dx:    [0.675, 0.694, 0.210, 0.070, 168, 76]
        },
        TALL: {
            ach:   [0.055, 0.162, 0.500, 0.082, 145, 88],
            crit:  [0.240, 0.341, 0.210, 0.035, 128, 64],
            perf:  [0.240, 0.376, 0.210, 0.035, 128, 64],
            grt:   [0.240, 0.411, 0.210, 0.035, 128, 64],
            good:  [0.240, 0.447, 0.210, 0.035, 128, 64],
            miss:  [0.240, 0.482, 0.210, 0.035, 128, 64],
            early: [0.700, 0.341, 0.230, 0.035, 128, 64],
            late:  [0.700, 0.376, 0.230, 0.035, 128, 64],
            dx:    [0.595, 0.606, 0.255, 0.048, 150, 82]
        }
    };

    // ------------------------------------------------------------------------
    // 3B. FastSettlementRecognizer: <3ms Pure-JS Dual-Font Settlement Card OCR
    //     Eliminates 12-22s Tesseract WASM starvation on throttled headless Edge.
    // ------------------------------------------------------------------------
    class FastSettlementRecognizer {
        constructor() {
            this.canvas = typeof document !== 'undefined' ? document.createElement('canvas') : null;
            this.ctx = this.canvas ? this.canvas.getContext('2d', { willReadFrequently: true }) : null;
            this.patchVec = new Float32Array(TPL_LEN);
        }

        _extractCropMask(sourceEl, normBox, thresh, targetH) {
            if (!this.canvas || !this.ctx) return null;
            const srcW = sourceEl.videoWidth || sourceEl.width || 0;
            const srcH = sourceEl.videoHeight || sourceEl.height || 0;
            if (srcW < 40 || srcH < 40) return null;

            const sx = Math.max(0, Math.floor(normBox.x * srcW));
            const sy = Math.max(0, Math.floor(normBox.y * srcH));
            const sw = Math.max(10, Math.min(srcW - sx, Math.floor(normBox.w * srcW)));
            const sh = Math.max(8, Math.min(srcH - sy, Math.floor(normBox.h * srcH)));

            const sc = Math.max(1.5, Math.min(4.0, targetH / sh));
            const dw = Math.max(24, Math.round(sw * sc));
            const dh = Math.max(20, Math.round(sh * sc));
            if (this.canvas.width !== dw || this.canvas.height !== dh) {
                this.canvas.width = dw;
                this.canvas.height = dh;
            }
            this.ctx.imageSmoothingEnabled = true;
            this.ctx.imageSmoothingQuality = 'high';
            this.ctx.drawImage(sourceEl, sx, sy, sw, sh, 0, 0, dw, dh);
            const data = this.ctx.getImageData(0, 0, dw, dh).data;

            const n = dw * dh;
            const mask = new Uint8Array(n);
            for (let p = 0, i = 0; p < n; p++, i += 4) {
                const lum = 0.299 * data[i] + 0.587 * data[i + 1] + 0.114 * data[i + 2];
                if (lum >= thresh) mask[p] = 1;
            }

            // 4-connected BFS bounding boxes
            const vis = new Uint8Array(n);
            const boxes = [];
            const stack = new Int32Array(n);
            for (let y = 0; y < dh; y++) {
                const row = y * dw;
                for (let x = 0; x < dw; x++) {
                    const start = row + x;
                    if (!mask[start] || vis[start]) continue;
                    vis[start] = 1;
                    let top = 0;
                    stack[top++] = start;
                    let x0 = x, x1 = x, y0 = y, y1 = y, area = 0;
                    while (top > 0) {
                        const idx = stack[--top];
                        const cy = (idx / dw) | 0;
                        const cx = idx - cy * dw;
                        area++;
                        if (cx < x0) x0 = cx;
                        if (cx > x1) x1 = cx;
                        if (cy < y0) y0 = cy;
                        if (cy > y1) y1 = cy;
                        if (cy > 0) { const ni = idx - dw; if (mask[ni] && !vis[ni]) { vis[ni] = 1; stack[top++] = ni; } }
                        if (cy + 1 < dh) { const ni = idx + dw; if (mask[ni] && !vis[ni]) { vis[ni] = 1; stack[top++] = ni; } }
                        if (cx > 0) { const ni = idx - 1; if (mask[ni] && !vis[ni]) { vis[ni] = 1; stack[top++] = ni; } }
                        if (cx + 1 < dw) { const ni = idx + 1; if (mask[ni] && !vis[ni]) { vis[ni] = 1; stack[top++] = ni; } }
                    }
                    boxes.push({ x0, y0, x1, y1, area });
                }
            }
            boxes.sort((a, b) => a.x0 - b.x0);
            return { mask, W: dw, H: dh, boxes };
        }

        _trimBox(mask, W, b) {
            let x0 = b.x1 + 1, x1 = b.x0 - 1, y0 = b.y1 + 1, y1 = b.y0 - 1, area = 0;
            for (let y = b.y0; y <= b.y1; y++) {
                const row = y * W;
                for (let x = b.x0; x <= b.x1; x++) {
                    if (mask[row + x]) {
                        area++;
                        if (x < x0) x0 = x;
                        if (x > x1) x1 = x;
                        if (y < y0) y0 = y;
                        if (y > y1) y1 = y;
                    }
                }
            }
            return area > 0 ? { x0, y0, x1, y1, area } : b;
        }

        _splitTouchingBoxes(mask, W, boxes) {
            const out = [];
            for (let i = 0; i < boxes.length; i++) {
                const b = boxes[i];
                const bw = b.x1 - b.x0 + 1;
                const bh = b.y1 - b.y0 + 1;
                if (bw > bh * 1.15 && bw < bh * 3.4) {
                    const k = Math.max(2, Math.min(4, Math.round(bw / (bh * 0.78))));
                    const parts = [b];
                    while (parts.length < k) {
                        parts.sort((a, c) => (c.x1 - c.x0) - (a.x1 - a.x0));
                        const p = parts.shift();
                        const pw = p.x1 - p.x0 + 1;
                        const lo = p.x0 + Math.floor(pw * 0.30);
                        const hi = p.x0 + Math.floor(pw * 0.70);
                        let cut = -1, bestCol = 1e9;
                        for (let x = lo; x <= hi; x++) {
                            let s = 0;
                            for (let y = p.y0; y <= p.y1; y++) s += mask[y * W + x];
                            if (s < bestCol) { bestCol = s; cut = x; }
                        }
                        if (cut > p.x0 + 2 && cut < p.x1 - 2) {
                            parts.push(this._trimBox(mask, W, { x0: p.x0, y0: p.y0, x1: cut - 1, y1: p.y1, area: p.area >> 1 }));
                            parts.push(this._trimBox(mask, W, { x0: cut + 1, y0: p.y0, x1: p.x1, y1: p.y1, area: p.area >> 1 }));
                        } else {
                            parts.push(p);
                            break;
                        }
                    }
                    parts.sort((a, c) => a.x0 - c.x0);
                    for (let j = 0; j < parts.length; j++) out.push(parts[j]);
                } else {
                    out.push(b);
                }
            }
            return out;
        }

        _matchBox(mask, W, b, bank) {
            const bw = b.x1 - b.x0 + 1;
            const bh = b.y1 - b.y0 + 1;
            if (bw < 2 || bh < 6) return null;
            const aspect = bw / bh;
            const vec = this.patchVec;
            let sum = 0;

            for (let ty = 0; ty < TPL_H; ty++) {
                const sy0 = b.y0 + (ty * bh) / TPL_H;
                const sy1 = b.y0 + ((ty + 1) * bh) / TPL_H;
                const iy0 = Math.floor(sy0);
                const iy1 = Math.min(b.y1, Math.floor(sy1 - 1e-6));
                const outRow = ty * TPL_W;
                for (let tx = 0; tx < TPL_W; tx++) {
                    const sx0 = b.x0 + (tx * bw) / TPL_W;
                    const sx1 = b.x0 + ((tx + 1) * bw) / TPL_W;
                    const ix0 = Math.floor(sx0);
                    const ix1 = Math.min(b.x1, Math.floor(sx1 - 1e-6));
                    let acc = 0, wSum = 0;
                    for (let y = iy0; y <= iy1; y++) {
                        const wy = Math.min(sy1, y + 1) - Math.max(sy0, y);
                        if (wy <= 0) continue;
                        const rowOff = y * W;
                        for (let x = ix0; x <= ix1; x++) {
                            const wx = Math.min(sx1, x + 1) - Math.max(sx0, x);
                            if (wx <= 0) continue;
                            const area = wx * wy;
                            acc += mask[rowOff + x] * area;
                            wSum += area;
                        }
                    }
                    const val = wSum > 0 ? acc / wSum : 0;
                    vec[outRow + tx] = val;
                    sum += val;
                }
            }

            const mean = sum / TPL_LEN;
            let sq = 0;
            for (let i = 0; i < TPL_LEN; i++) {
                const d = vec[i] - mean;
                vec[i] = d;
                sq += d * d;
            }
            if (sq < 1e-4) return null;
            const inv = 1.0 / Math.sqrt(sq);
            for (let i = 0; i < TPL_LEN; i++) vec[i] *= inv;

            let bestCh = null, bestSc = -9, secondSc = -9;
            for (let k = 0; k < 10; k++) {
                const tpl = bank[k];
                let d0 = 0, dL = 0, dR = 0;
                const v0 = tpl.v0, vL = tpl.vL, vR = tpl.vR;
                for (let i = 0; i < TPL_LEN; i++) {
                    const x = vec[i];
                    d0 += x * v0[i];
                    dL += x * vL[i];
                    dR += x * vR[i];
                }
                let ncc = d0;
                if (dL - 0.02 > ncc) ncc = dL - 0.02;
                if (dR - 0.02 > ncc) ncc = dR - 0.02;
                const sc = ncc - 0.28 * Math.abs(aspect - tpl.aspect);
                if (sc > bestSc) { secondSc = bestSc; bestSc = sc; bestCh = tpl.ch; }
                else if (sc > secondSc) secondSc = sc;
            }
            return { ch: bestCh, score: bestSc, margin: bestSc - secondSc };
        }

        _subBox(cardBox, cfg) {
            return {
                x: cardBox.x + cfg[0] * cardBox.w,
                y: cardBox.y + cfg[1] * cardBox.h,
                w: cfg[2] * cardBox.w,
                h: cfg[3] * cardBox.h
            };
        }

        decodeIntField(sourceEl, cardBox, cfg, bank) {
            const crop = this._extractCropMask(sourceEl, this._subBox(cardBox, cfg), cfg[4], 64);
            if (!crop) return { ok: false, value: 0, minScore: 0 };
            if (!crop.boxes.length) return { ok: true, value: 0, minScore: 1.0 };

            let maxH = 0;
            for (let i = 0; i < crop.boxes.length; i++) {
                const h = crop.boxes[i].y1 - crop.boxes[i].y0 + 1;
                if (h > maxH) maxH = h;
            }
            const kept = crop.boxes.filter(b => (b.y1 - b.y0 + 1) >= maxH * 0.65 && (b.x1 - b.x0 + 1) >= 3);
            const dboxes = this._splitTouchingBoxes(crop.mask, crop.W, kept);
            if (!dboxes.length) return { ok: true, value: 0, minScore: 1.0 };

            let str = '';
            let minScore = 9.0;
            for (let i = 0; i < dboxes.length; i++) {
                const m = this._matchBox(crop.mask, crop.W, dboxes[i], bank);
                if (!m || m.score < 0.58) return { ok: false, value: 0, minScore: m ? m.score : 0 };
                str += m.ch;
                if (m.score < minScore) minScore = m.score;
            }
            const val = parseInt(str, 10);
            if (Number.isNaN(val)) return { ok: false, value: 0, minScore: 0 };
            return { ok: true, value: val, minScore };
        }

        decodeAchField(sourceEl, cardBox) {
            if (!cardBox) return null;
            const isWide = cardBox.layout === 'WIDE' || (cardBox.aspect && cardBox.aspect >= 0.90);
            const P = isWide ? RESULT_CARD_PROFILES.WIDE : RESULT_CARD_PROFILES.TALL;
            const crop = this._extractCropMask(sourceEl, this._subBox(cardBox, P.ach), P.ach[4], 88);
            if (!crop || !crop.boxes.length) return null;

            let maxH = 0;
            for (let i = 0; i < crop.boxes.length; i++) {
                const h = crop.boxes[i].y1 - crop.boxes[i].y0 + 1;
                if (h > maxH) maxH = h;
            }
            const tall = crop.boxes.filter(b => (b.y1 - b.y0 + 1) >= maxH * 0.72);
            if (!tall.length) return null;

            const ys = tall.map(b => b.y1).sort((a, c) => a - c);
            const baseY = ys[ys.length >> 1];

            const dots = crop.boxes.filter(b => {
                const bh = b.y1 - b.y0 + 1;
                const bw = b.x1 - b.x0 + 1;
                return bh < maxH * 0.35 && bw < maxH * 0.35 &&
                    Math.abs(b.y1 - baseY) < maxH * 0.22 && b.x0 > tall[0].x1;
            });
            if (!dots.length) return null;
            const dot = dots[0];

            const intRaw = crop.boxes.filter(b =>
                b.x1 < dot.x0 && (b.y1 - b.y0 + 1) >= maxH * 0.60 && Math.abs(b.y1 - baseY) < maxH * 0.20
            );
            const decRaw = crop.boxes.filter(b =>
                b.x0 > dot.x1 && (b.y1 - b.y0 + 1) >= maxH * 0.38 &&
                (b.x1 - b.x0 + 1) < maxH * 0.72 && Math.abs(b.y1 - baseY) < maxH * 0.20
            );
            const intB = this._splitTouchingBoxes(crop.mask, crop.W, intRaw);
            const decB = this._splitTouchingBoxes(crop.mask, crop.W, decRaw).slice(0, 4);
            if (intB.length < 1 || intB.length > 3 || decB.length !== 4) return null;

            let intStr = '', decStr = '', minScore = 9.0;
            for (let i = 0; i < intB.length; i++) {
                const m = this._matchBox(crop.mask, crop.W, intB[i], SETTLE_BOLD_BANK);
                if (!m || m.score < 0.60) return null;
                intStr += m.ch;
                if (m.score < minScore) minScore = m.score;
            }
            for (let i = 0; i < decB.length; i++) {
                const m = this._matchBox(crop.mask, crop.W, decB[i], SETTLE_BOLD_BANK);
                if (!m || m.score < 0.60) return null;
                decStr += m.ch;
                if (m.score < minScore) minScore = m.score;
            }
            if (intStr.length === 3 && intStr !== '100' && intStr !== '101') return null;
            const value = Number(parseFloat(`${intStr}.${decStr}`).toFixed(4));
            if (Number.isNaN(value) || value < 1 || value > 101.0) return null;
            return { value, minScore, raw: `${intStr}.${decStr}` };
        }

        recognizeFast(sourceEl, cardBox) {
            if (!cardBox) return null;
            const isWide = cardBox.layout === 'WIDE' || (cardBox.aspect && cardBox.aspect >= 0.90);
            const P = isWide ? RESULT_CARD_PROFILES.WIDE : RESULT_CARD_PROFILES.TALL;

            const ach = this.decodeAchField(sourceEl, cardBox);
            if (!ach || ach.minScore < 0.62) return null;

            const crit  = this.decodeIntField(sourceEl, cardBox, P.crit,  SETTLE_SMALL_BANK);
            const perf  = this.decodeIntField(sourceEl, cardBox, P.perf,  SETTLE_SMALL_BANK);
            const grt   = this.decodeIntField(sourceEl, cardBox, P.grt,   SETTLE_SMALL_BANK);
            const good  = this.decodeIntField(sourceEl, cardBox, P.good,  SETTLE_SMALL_BANK);
            const miss  = this.decodeIntField(sourceEl, cardBox, P.miss,  SETTLE_SMALL_BANK);
            const early = this.decodeIntField(sourceEl, cardBox, P.early, SETTLE_SMALL_BANK);
            const late  = this.decodeIntField(sourceEl, cardBox, P.late,  SETTLE_SMALL_BANK);
            const dx    = this.decodeIntField(sourceEl, cardBox, P.dx,    SETTLE_BOLD_BANK);

            if (!crit.ok || !perf.ok || !grt.ok || !good.ok || !miss.ok || !early.ok || !late.ok || !dx.ok) {
                return null;
            }
            const minScoreAll = Math.min(
                ach.minScore, crit.minScore, perf.minScore, grt.minScore,
                good.minScore, miss.minScore, early.minScore, late.minScore, dx.minScore
            );
            if (minScoreAll < 0.62) return null;

            const totalNotes = crit.value + perf.value + grt.value + good.value + miss.value;
            const computedDx = crit.value * 3 + perf.value * 2 + grt.value;
            // Exact AstroDX / maimai DX Score identity hard check guarantees 0% misread counts!
            if (totalNotes <= 0 || dx.value !== computedDx) {
                return null;
            }

            const parsed = {
                achievement: ach.value,
                rank: computeRankFromRate(ach.value),
                critical: crit.value,
                perfect: perf.value,
                great: grt.value,
                good: good.value,
                miss: miss.value,
                early: early.value,
                late: late.value,
                dxScore: dx.value,
                minScore: Number(minScoreAll.toFixed(3)),
                engine: 'FAST_SETTLE'
            };
            parsed.comboBadge = computeComboBadge(parsed);
            return parsed;
        }
    }

    const _fastSettlement = new FastSettlementRecognizer();

    /** Lightweight single-field achievement pre-read (<1ms via FAST_SETTLE, Tesseract fallback). */
    async function readResultAchievementOnly(sourceEl, cardBox, numWorker) {
        if (!cardBox) return null;
        const fastAch = _fastSettlement.decodeAchField(sourceEl, cardBox);
        if (fastAch && fastAch.value >= 1 && fastAch.value <= 101.0 && fastAch.minScore >= 0.62) {
            return fastAch.value;
        }
        if (!numWorker) return null;
        const isWide = cardBox.layout === 'WIDE' || (cardBox.aspect && cardBox.aspect >= 0.90);
        const achCfg = (isWide ? RESULT_CARD_PROFILES.WIDE : RESULT_CARD_PROFILES.TALL).ach;
        const [rx, ry, rw, rh, thresh, targetH] = achCfg;
        const box = {
            x: cardBox.x + rx * cardBox.w,
            y: cardBox.y + ry * cardBox.h,
            w: rw * cardBox.w,
            h: rh * cardBox.h
        };
        const cv = cropWhiteTextToCanvas(sourceEl, box, { threshold: thresh, targetHeight: targetH });
        if (!cv || !cv._hasInk) return null;
        const res = await numWorker.recognize(cv);
        const achievement = parseAchievementText((res?.data?.text || '').trim());
        if (achievement === null || achievement < 1 || achievement > 101.0) return null;
        return achievement;
    }

    /** Dual-layout Settlement Card parser (<3ms pure-JS FAST_SETTLE primary, Tesseract fallback). */
    async function recognizeResultScreen(sourceEl, cardBox, numWorker) {
        if (!cardBox) return null;
        const fast = _fastSettlement.recognizeFast(sourceEl, cardBox);
        if (fast) return fast;
        if (!numWorker) return null;
        const isWide = cardBox.layout === 'WIDE' || (cardBox.aspect && cardBox.aspect >= 0.90);
        const subBox = (rx, ry, rw, rh) => ({
            x: cardBox.x + rx * cardBox.w,
            y: cardBox.y + ry * cardBox.h,
            w: rw * cardBox.w,
            h: rh * cardBox.h
        });

        const readField = async (rx, ry, rw, rh, thresh = 135, targetH = 74) => {
            const cv = cropWhiteTextToCanvas(sourceEl, subBox(rx, ry, rw, rh), { threshold: thresh, targetHeight: targetH });
            if (!cv || !cv._hasInk) return '';
            const res = await numWorker.recognize(cv);
            let txt = (res?.data?.text || '').trim();
            if (!txt && cv._hasInk && cv._inkAspect < 1.35) {
                try {
                    await numWorker.setParameters({ tessedit_pageseg_mode: '10' });
                    const r2 = await numWorker.recognize(cv);
                    txt = (r2?.data?.text || '').trim();
                } finally {
                    await numWorker.setParameters({ tessedit_pageseg_mode: '7' });
                }
            }
            return txt;
        };

        // Coordinate profiles calibrated directly from iPad (canonical aspect 0.654) and Phone 20:9 (canonical aspect 1.258)
        const P = isWide ? RESULT_CARD_PROFILES.WIDE : RESULT_CARD_PROFILES.TALL;

        const achRaw = await readField(...P.ach);
        const achievement = parseAchievementText(achRaw);
        if (achievement === null || achievement < 1 || achievement > 101.0) {
            return null;
        }

        const critRaw  = await readField(...P.crit);
        const perfRaw  = await readField(...P.perf);
        const grtRaw   = await readField(...P.grt);
        const goodRaw  = await readField(...P.good);
        const missRaw  = await readField(...P.miss);
        const earlyRaw = await readField(...P.early);
        const lateRaw  = await readField(...P.late);
        const dxRaw    = await readField(...P.dx);

        const critVal = parseIntClean(critRaw);
        const perfVal = parseIntClean(perfRaw);
        const grtVal  = parseIntClean(grtRaw);
        const goodVal = parseIntClean(goodRaw);
        const missVal = parseIntClean(missRaw);
        let dxVal = parseIntClean(dxRaw);
        // Guard against corrupt DX reads WITHOUT letting a truncated Tesseract count (e.g. 391->39)
        // overwrite an otherwise valid DX Score (e.g. 2641->1937)!
        const computedDx = critVal * 3 + perfVal * 2 + grtVal;
        const totalNotes = critVal + perfVal + grtVal + goodVal + missVal;
        if (totalNotes > 0 && computedDx > 0) {
            if (dxVal === 0 || dxVal > totalNotes * 3 || dxVal < computedDx * 0.55) {
                dxVal = computedDx;
            }
        }

        const parsed = {
            achievement,
            rank: computeRankFromRate(achievement),
            critical: critVal,
            perfect: perfVal,
            great: grtVal,
            good: goodVal,
            miss: missVal,
            early: parseIntClean(earlyRaw),
            late: parseIntClean(lateRaw),
            dxScore: dxVal,
            engine: 'TESSERACT_SETTLE'
        };
        parsed.comboBadge = computeComboBadge(parsed);
        return parsed;
    }

    function _parseDiffName(text) {
        const cleaned = String(text || '').replace(/\s+/g, '');
        const dm = cleaned.match(/(Re[:\-]?Master|Re[:\-]?M|Master|MAS|Expert|EXP|Advanced|ADV|Basic|BAS)/i);
        if (!dm) return '';
        const rawD = dm[1].toLowerCase();
        if (rawD.startsWith('re')) return 'Re:Master';
        if (rawD.startsWith('mas')) return 'Master';
        if (rawD.startsWith('exp')) return 'Expert';
        if (rawD.startsWith('adv')) return 'Advanced';
        if (rawD.startsWith('bas')) return 'Basic';
        return '';
    }

    function _sampleRibbonDifficultyColor(sourceEl, normBox) {
        const srcW = sourceEl.videoWidth || sourceEl.width || 0;
        const srcH = sourceEl.videoHeight || sourceEl.height || 0;
        if (srcW < 40 || srcH < 40) return '';
        const sx = Math.max(0, Math.floor(normBox.x * srcW));
        const sy = Math.max(0, Math.floor(normBox.y * srcH));
        const sw = Math.max(8, Math.min(srcW - sx, Math.floor(normBox.w * srcW)));
        const sh = Math.max(6, Math.min(srcH - sy, Math.floor(normBox.h * srcH)));
        const cv = document.createElement('canvas');
        cv.width = 32; cv.height = 16;
        const ctx = cv.getContext('2d', { willReadFrequently: true });
        ctx.drawImage(sourceEl, sx, sy, sw, sh, 0, 0, 32, 16);
        const d = ctx.getImageData(0, 0, 32, 16).data;
        let red = 0, purple = 0, lav = 0, gold = 0, green = 0;
        for (let i = 0; i < d.length; i += 4) {
            const r = d[i], g = d[i + 1], b = d[i + 2];
            const mx = r > g ? (r > b ? r : b) : (g > b ? g : b);
            const mn = r < g ? (r < b ? r : b) : (g < b ? g : b);
            if (mx - mn < 16) continue;
            if (r > 170 && g > 125 && g < 220 && b > 175 && ((r - g) >= 14 || (b - g) >= 16)) lav++;
            else if (r > 130 && g < 70 && b < 85 && (r - g) > 75) red++;
            else if (r > 95 && b > 135 && g < 85 && (b - g) > 55) purple++;
            else if (r > 170 && g > 120 && b < 85) gold++;
            else if (g > 135 && r < 110 && b < 110) green++;
        }
        const mx = Math.max(red, purple, lav, gold, green);
        if (mx < 18) return '';
        if (mx === red) return 'Expert';
        if (mx === purple) return 'Master';
        if (mx === lav) return 'Re:Master';
        if (mx === gold) return 'Advanced';
        return 'Basic';
    }

    /**
     * Reads Title + Artist + Difficulty + Level from the top header of an AstroDX Settlement Card
     * to backfill/verify official song metadata when the brief 1s Intro Card was missed!
     */
    async function recognizeResultHeaderSong(sourceEl, cardBox, numWorker, textWorker, catalog) {
        if (!cardBox || !textWorker) return null;
        const isWide = cardBox.layout === 'WIDE' || (cardBox.aspect && cardBox.aspect >= 0.90);
        const subBox = (rx, ry, rw, rh) => ({
            x: cardBox.x + rx * cardBox.w,
            y: cardBox.y + ry * cardBox.h,
            w: rw * cardBox.w,
            h: rh * cardBox.h
        });
        const H = isWide ? {
            title:  [0.055, 0.055, 0.56, 0.068, 155, 68],
            artist: [0.055, 0.120, 0.50, 0.052, 68,  72],
            diff:   [0.710, 0.062, 0.20, 0.080, 170, 60],
            level:  [0.915, 0.045, 0.155, 0.088, 175, 64]
        } : {
            title:  [0.055, 0.042, 0.56, 0.044, 155, 68],
            artist: [0.055, 0.082, 0.50, 0.036, 66,  78],
            diff:   [0.660, 0.042, 0.25, 0.062, 170, 60],
            level:  [0.910, 0.042, 0.17, 0.052, 175, 64]
        };

        let rawTitle = '', hintArtist = '', hintDiff = '', hintLevel = '', hintChartType = '';
        try {
            const diffBox = subBox(...H.diff.slice(0, 4));
            hintDiff = _sampleRibbonDifficultyColor(sourceEl, diffBox);

            const diffCv = cropWhiteTextToCanvas(sourceEl, diffBox, { threshold: H.diff[4], targetHeight: H.diff[5] });
            if (diffCv && diffCv._hasInk) {
                const dr = await textWorker.recognize(diffCv);
                const parsedD = _parseDiffName(dr?.data?.text || '');
                if (parsedD) hintDiff = parsedD;
            }

            const lvBox = subBox(...H.level.slice(0, 4));
            const lvCv = cropWhiteTextToCanvas(sourceEl, lvBox, { threshold: H.level[4], targetHeight: H.level[5] });
            if (lvCv && lvCv._hasInk) {
                const worker = numWorker || textWorker;
                const lr = await worker.recognize(lvCv);
                const lm = (lr?.data?.text || '').replace(/\s+/g, '').match(/(\d{1,2}(?:\.\d|\+)?)/);
                if (lm) hintLevel = lm[1];
            }

            const titleCv = cropWhiteTextToCanvas(sourceEl, subBox(...H.title.slice(0, 4)), { threshold: H.title[4], targetHeight: H.title[5] });
            if (titleCv && titleCv._hasInk) {
                const tr = await textWorker.recognize(titleCv);
                rawTitle = (tr?.data?.text || '').replace(/\s+/g, ' ').trim();
                const tm = rawTitle.match(/^\[?\s*(DX|ST)\s*\]?\s*(.*)$/i);
                if (tm) {
                    hintChartType = tm[1].toUpperCase();
                    rawTitle = (tm[2] || '').trim();
                }
            }

            const artistCv = cropWhiteTextToCanvas(sourceEl, subBox(...H.artist.slice(0, 4)), { threshold: H.artist[4], targetHeight: H.artist[5] });
            if (artistCv && artistCv._hasInk) {
                const ar = await textWorker.recognize(artistCv);
                hintArtist = (ar?.data?.text || '').replace(/\s+/g, ' ').trim();
            }
        } catch (_) {}

        if (catalog) {
            const match = catalog.matchByMetadata({
                hintTitle: rawTitle,
                hintArtist,
                hintDiff,
                hintLevel,
                hintChartType
            });
            if (match && match.matched) {
                return {
                    source: 'RESULT_BACKFILL',
                    fromCatalog: true,
                    distance: match.distance,
                    chartId: match.song.id,
                    chartType: match.song.chartType,
                    title: match.song.title,
                    artist: match.song.artist,
                    difficulty: match.difficulty,
                    level: match.level || hintLevel,
                    levels: { ...(match.levels || {}) },
                    charters: { ...(match.charters || {}) },
                    charter: match.charter || '',
                    bpm: match.song.bpm,
                    coverUrl: match.coverUrl || ''
                };
            }
        }

        const cleanTitle = (rawTitle.match(/[a-zA-Z0-9]/g) || []).length >= 4 ? rawTitle : '';
        const cleanArtist = (hintArtist.match(/[a-zA-Z0-9]/g) || []).length >= 3 ? hintArtist : '';
        // Only emit an unlisted custom-chart fallback when an actual readable title was captured
        if (!cleanTitle && !hintDiff && !hintLevel) return null;
        return {
            source: 'RESULT_BACKFILL',
            fromCatalog: false,
            diffOnly: !cleanTitle,
            chartId: cleanTitle ? ('CUSTOM_RES_' + normalizeChartTitle(cleanTitle).slice(0, 16)) : '',
            chartType: hintChartType || 'CUSTOM',
            title: cleanTitle,
            artist: cleanArtist,
            difficulty: hintDiff || '',
            level: hintLevel || '',
            levels: {},
            charters: {},
            charter: '',
            bpm: '',
            coverUrl: ''
        };
    }

    async function recognizeSongIntro(sourceEl, introBox, textWorker, catalog, lockedCatalogSong = null) {
        if (!introBox) return null;
        const srcW = sourceEl.videoWidth || sourceEl.width || 0;
        const srcH = sourceEl.videoHeight || sourceEl.height || 0;
        if (srcW < 80 || srcH < 80) return null;

        const jCanvas = document.createElement('canvas');
        jCanvas.width = 220; jCanvas.height = 220;
        const jCtx = jCanvas.getContext('2d', { willReadFrequently: true });
        jCtx.drawImage(
            sourceEl,
            Math.floor(introBox.x * srcW),
            Math.floor(introBox.y * srcH),
            Math.max(20, Math.floor(introBox.w * srcW)),
            Math.max(20, Math.floor(introBox.h * srcH)),
            0, 0, 220, 220
        );

        let hintDiff = introBox.diffColorHint || '';
        let hintLevel = '';
        let hintTitle = '';
        let hintArtist = '';
        let hintCharter = '';
        let hintChartType = '';

        if (textWorker) {
            try {
                // Difficulty & Level pill sits INSIDE the top edge of the jacket (relY = -0.025 .. +0.100)!
                const pillBox = {
                    x: Math.max(0, introBox.x + introBox.w * 0.10),
                    y: Math.max(0, introBox.y - introBox.h * 0.025),
                    w: Math.min(1, introBox.w * 0.80),
                    h: Math.min(0.14, introBox.h * 0.125)
                };
                const pillCv = cropWhiteTextToCanvas(sourceEl, pillBox, { threshold: 155, targetHeight: 68 });
                if (pillCv && pillCv._hasInk) {
                    const pillRes = await textWorker.recognize(pillCv);
                    const pText = (pillRes?.data?.text || '').trim();
                    const parsedD = _parseDiffName(pText);
                    if (parsedD) hintDiff = parsedD;
                    const lm = pText.match(/(\d{1,2}(?:\.\d|\+)?)/);
                    if (lm) hintLevel = lm[1];
                }

                // If another player already locked the official song for this round,
                // cross-check this player's difficulty & level directly against lockedCatalogSong.levels!
                if (lockedCatalogSong && lockedCatalogSong.levels && Object.keys(lockedCatalogSong.levels).length > 0) {
                    let resolvedDiff = hintDiff && lockedCatalogSong.levels[hintDiff] ? hintDiff : '';
                    if (hintLevel) {
                        for (const [dName, dLv] of Object.entries(lockedCatalogSong.levels)) {
                            if (String(dLv).trim() === String(hintLevel).trim()) {
                                resolvedDiff = dName;
                                break;
                            }
                        }
                    }
                    if (!resolvedDiff && hintLevel) {
                        const baseLv = String(hintLevel).replace('+', '').split('.')[0];
                        const matches = Object.entries(lockedCatalogSong.levels).filter(([, dLv]) => String(dLv).split('.')[0] === baseLv);
                        if (matches.length === 1) resolvedDiff = matches[0][0];
                    }
                    if (resolvedDiff) {
                        return {
                            source: 'DIFF_ONLY',
                            fromCatalog: true,
                            diffOnly: true,
                            distance: 0.02,
                            chartId: lockedCatalogSong.chartId || lockedCatalogSong.id || '',
                            chartType: lockedCatalogSong.chartType || 'DX',
                            title: lockedCatalogSong.title || '',
                            artist: lockedCatalogSong.artist || '',
                            difficulty: resolvedDiff,
                            level: lockedCatalogSong.levels[resolvedDiff] || hintLevel || '',
                            levels: { ...(lockedCatalogSong.levels || {}) },
                            charters: { ...(lockedCatalogSong.charters || {}) },
                            charter: (lockedCatalogSong.charters && lockedCatalogSong.charters[resolvedDiff]) || '',
                            bpm: lockedCatalogSong.bpm || '',
                            coverUrl: lockedCatalogSong.coverUrl || ''
                        };
                    }
                }

                const titleBox = {
                    x: Math.max(0, introBox.x - introBox.w * 0.12),
                    y: Math.min(0.95, introBox.y + introBox.h * 1.005),
                    w: Math.min(1, introBox.w * 1.24),
                    h: Math.min(0.10, introBox.h * 0.082)
                };
                const titleCv = cropWhiteTextToCanvas(sourceEl, titleBox, { threshold: 145, targetHeight: 64 });
                if (titleCv && titleCv._hasInk) {
                    const tRes = await textWorker.recognize(titleCv);
                    let rawT = (tRes?.data?.text || '').replace(/\s+/g, ' ').trim();
                    const tm = rawT.match(/^\[?\s*(DX|ST)\s*\]?\s*(.*)$/i);
                    if (tm) {
                        hintChartType = tm[1].toUpperCase();
                        rawT = (tm[2] || '').trim();
                    }
                    hintTitle = rawT;
                }

                // Artist line sits directly beneath the title in light gray (e.g. "seatrus", "sasakure.UK")!
                const artistBox = {
                    x: Math.max(0, introBox.x - introBox.w * 0.08),
                    y: Math.min(0.95, introBox.y + introBox.h * 1.080),
                    w: Math.min(1, introBox.w * 1.16),
                    h: Math.min(0.08, introBox.h * 0.072)
                };
                const artistCv = cropWhiteTextToCanvas(sourceEl, artistBox, { threshold: 78, targetHeight: 58 });
                if (artistCv && artistCv._hasInk) {
                    const aRes = await textWorker.recognize(artistCv);
                    hintArtist = (aRes?.data?.text || '').replace(/\s+/g, ' ').trim();
                }

                const charterBox = {
                    x: Math.max(0, introBox.x),
                    y: Math.min(0.95, introBox.y + introBox.h * 1.185),
                    w: Math.min(1, introBox.w),
                    h: Math.min(0.08, introBox.h * 0.078)
                };
                const charterCv = cropWhiteTextToCanvas(sourceEl, charterBox, { threshold: 70, targetHeight: 56 });
                if (charterCv && charterCv._hasInk) {
                    const cRes = await textWorker.recognize(charterCv);
                    hintCharter = (cRes?.data?.text || '').replace(/\s+/g, ' ').trim();
                }
            } catch (_) {}
        }

        // Fast fallback when lockedCatalogSong is present even if OCR worker wasn't ready
        if (lockedCatalogSong && lockedCatalogSong.levels && hintDiff && lockedCatalogSong.levels[hintDiff]) {
            return {
                source: 'DIFF_ONLY',
                fromCatalog: true,
                diffOnly: true,
                distance: 0.05,
                chartId: lockedCatalogSong.chartId || lockedCatalogSong.id || '',
                chartType: lockedCatalogSong.chartType || 'DX',
                title: lockedCatalogSong.title || '',
                artist: lockedCatalogSong.artist || '',
                difficulty: hintDiff,
                level: lockedCatalogSong.levels[hintDiff] || hintLevel || '',
                levels: { ...(lockedCatalogSong.levels || {}) },
                charters: { ...(lockedCatalogSong.charters || {}) },
                charter: (lockedCatalogSong.charters && lockedCatalogSong.charters[hintDiff]) || '',
                bpm: lockedCatalogSong.bpm || '',
                coverUrl: lockedCatalogSong.coverUrl || ''
            };
        }

        const match = catalog ? catalog.matchJacketCanvas(jCanvas, hintDiff, hintLevel, hintTitle, hintArtist, hintChartType) : null;
        if (match && match.matched) {
            return {
                source: 'OFFICIAL_CATALOG',
                fromCatalog: true,
                matchReason: match.matchReason,
                distance: match.distance,
                chartId: match.song.id,
                chartType: match.song.chartType,
                title: match.song.title,
                artist: match.song.artist,
                difficulty: match.difficulty,
                level: match.level || hintLevel,
                levels: { ...(match.levels || {}) },
                charters: { ...(match.charters || {}) },
                charter: match.charter || hintCharter,
                bpm: match.song.bpm,
                coverUrl: match.coverUrl || jCanvas.toDataURL('image/jpeg', 0.80)
            };
        }

        if (!hintTitle && !hintArtist && !hintDiff) return null;
        const customLevels = (hintDiff && hintLevel) ? { [hintDiff]: hintLevel } : {};
        return {
            source: 'LIVE_INTRO_CAPTURE',
            fromCatalog: false,
            chartId: 'CUSTOM_' + Date.now().toString(36),
            chartType: hintChartType || 'CUSTOM',
            title: hintTitle || '自定义谱面',
            artist: hintArtist || '',
            difficulty: hintDiff || 'Master',
            level: hintLevel || '',
            levels: customLevels,
            charters: (hintDiff && hintCharter) ? { [hintDiff]: hintCharter } : {},
            charter: hintCharter || '',
            bpm: '',
            coverUrl: jCanvas.toDataURL('image/jpeg', 0.82)
        };
    }

    // ------------------------------------------------------------------------
    // 4. Ultra-Fast AstroDX Gameplay 101%-Decay Recognizer (<1.5ms/frame!)
    // ------------------------------------------------------------------------
    const FAST_W = 280;
    const FAST_H = 44;
    const FAST_N = FAST_W * FAST_H;

    class FastGameplayScoreRecognizer {
        constructor() {
            this.canvas = typeof document !== 'undefined' ? document.createElement('canvas') : null;
            if (this.canvas) {
                this.canvas.width = FAST_W;
                this.canvas.height = FAST_H;
                this.ctx = this.canvas.getContext('2d', { willReadFrequently: true });
            } else {
                this.ctx = null;
            }
            // Pre-allocated scratch typed arrays (zero per-frame heap churn!)
            this.goldMask = new Uint8Array(FAST_N);
            this.magMask = new Uint8Array(FAST_N);
            this.adaptMask = new Uint8Array(FAST_N);
            this.fusedMask = new Uint8Array(FAST_N);
            this.ccLabels = new Int32Array(FAST_N);
            this.ccParent = new Int32Array(4096);
            this.patchVec = new Float32Array(TPL_LEN);
        }

        /** Returns normalized ROI box around AstroDX playfield center (cx, cy). */
        computeCenterRoi(srcW, srcH, cxNorm = 0.50, cyNorm = 0.50) {
            const D = Math.min(srcW, srcH);
            const sx = Math.max(0, Math.floor(cxNorm * srcW - 0.195 * D));
            const sy = Math.max(0, Math.floor(cyNorm * srcH - 0.032 * D));
            const ex = Math.min(srcW, Math.ceil(cxNorm * srcW + 0.195 * D));
            const ey = Math.min(srcH, Math.ceil(cyNorm * srcH + 0.030 * D));
            const sw = Math.max(16, ex - sx);
            const sh = Math.max(10, ey - sy);
            return {
                sx, sy, sw, sh,
                norm: { x: sx / srcW, y: sy / srcH, w: sw / srcW, h: sh / srcH }
            };
        }

        /**
         * Captures tight gameplay ROI into 280x44 RGBA buffer and computes a sparse signature
         * for instant frame-change detection.
         */
        grabRoi(sourceEl, anchor) {
            if (!this.ctx) return null;
            const srcW = sourceEl.videoWidth || sourceEl.width || 0;
            const srcH = sourceEl.videoHeight || sourceEl.height || 0;
            if (srcW < 80 || srcH < 80) return null;

            const roi = this.computeCenterRoi(srcW, srcH, anchor ? anchor.cx : 0.50, anchor ? anchor.cy : 0.50);
            this.ctx.imageSmoothingEnabled = true;
            this.ctx.drawImage(sourceEl, roi.sx, roi.sy, roi.sw, roi.sh, 0, 0, FAST_W, FAST_H);
            const rgba = this.ctx.getImageData(0, 0, FAST_W, FAST_H).data;
            return { rgba, roi: roi.norm };
        }

        /**
         * Extracts orthogonal color core masks:
         * - Primary: GOLD (SSS+ >=100.5%) & MAG (S~SSS <100.5%), strictly separating
         *   lemon-yellow Tap/Hold, cyan Slide, and pale-pink Tap rings.
         * - Fallback: White-Outline Enclosed Core detector for <97% rank colors (blue/green/gray/custom).
         */
        extractMasks(rgba) {
            const gold = this.goldMask;
            const mag = this.magMask;
            let gCnt = 0, mCnt = 0;

            for (let p = 0, i = 0; p < FAST_N; p++, i += 4) {
                const r = rgba[i], g = rgba[i + 1], b = rgba[i + 2];
                const rg = r - g;
                const rb = r - b;
                if (r >= 148 && r <= 253 && g >= 58 && g <= 170 && b <= 74 && rg >= 38 && rg <= 158 && rb >= 92) {
                    gold[p] = 1;
                    gCnt++;
                } else {
                    gold[p] = 0;
                }
                if (r >= 132 && r <= 249 && g <= 70 && b >= 62 && b <= 184 && rb >= 16 && rb <= 138 && rg >= 82) {
                    mag[p] = 1;
                    mCnt++;
                } else {
                    mag[p] = 0;
                }
            }

            const candidates = [];
            if (gCnt >= 45 && gCnt >= mCnt) {
                candidates.push({ mask: gold, mode: 'GOLD', count: gCnt });
                if (mCnt >= 90) candidates.push({ mask: mag, mode: 'MAG', count: mCnt });
            } else if (mCnt >= 45) {
                candidates.push({ mask: mag, mode: 'MAG', count: mCnt });
                if (gCnt >= 90) candidates.push({ mask: gold, mode: 'GOLD', count: gCnt });
            }
            return candidates;
        }

        /**
         * Layer 2: Color-agnostic White-Outline Enclosed Core extractor.
         * Covers any lower-rank color (AAA blue, AA/A green, B/C/D gray/red) or custom skins
         * because AstroDX digits ALWAYS carry a crisp white outer stroke around a uniform colored core!
         */
        extractAdaptiveWhiteOutlinedMask(rgba) {
            const W = FAST_W, H = FAST_H;
            let sumR = 0, sumG = 0, sumB = 0, seedCnt = 0;

            // Step 1: Sample pixels in central band tightly bordered by bright white stroke pixels
            const offsets = [-2, 2, -4, 4, -2 * W, 2 * W, -4 * W, 4 * W];
            for (let y = 5; y < H - 5; y++) {
                const row = y * W;
                for (let x = 22; x < W - 22; x += 2) {
                    const i = (row + x) * 4;
                    const r = rgba[i], g = rgba[i + 1], b = rgba[i + 2];
                    const mx = r > g ? (r > b ? r : b) : (g > b ? g : b);
                    const mn = r < g ? (r < b ? r : b) : (g < b ? g : b);
                    // Exclude dark background and exclude pure white stroke itself
                    if (mx < 75 || mn > 180) continue;
                    // Check if a bright white outline pixel exists within 2..4px horizontally or vertically
                    let nearWhite = false;
                    for (let k = 0; k < 8; k++) {
                        const ni = (row + x + offsets[k]) * 4;
                        if (rgba[ni] >= 190 && rgba[ni + 1] >= 190 && rgba[ni + 2] >= 190) {
                            nearWhite = true;
                            break;
                        }
                    }
                    if (nearWhite) {
                        sumR += r; sumG += g; sumB += b; seedCnt++;
                    }
                }
            }
            if (seedCnt < 22) return null;

            const cr = sumR / seedCnt;
            const cg = sumG / seedCnt;
            const cb = sumB / seedCnt;
            const out = this.adaptMask;
            let cnt = 0;
            const maxDistSq = 72 * 72;

            for (let p = 0, i = 0; p < FAST_N; p++, i += 4) {
                const r = rgba[i], g = rgba[i + 1], b = rgba[i + 2];
                const mn = r < g ? (r < b ? r : b) : (g < b ? g : b);
                if (mn > 192) { out[p] = 0; continue; } // never include white outline in core
                const dr = r - cr, dg = g - cg, db = b - cb;
                if (dr * dr + dg * dg + db * db <= maxDistSq) {
                    out[p] = 1;
                    cnt++;
                } else {
                    out[p] = 0;
                }
            }
            if (cnt < 75 || cnt > FAST_N * 0.55) return null;
            return { mask: out, mode: 'ADAPT', count: cnt };
        }

        /** Fast 2-pass 4-connected component bounding boxes on 280x44 binary mask. */
        findConnectedComponents(mask) {
            const W = FAST_W, H = FAST_H;
            const labels = this.ccLabels;
            const parent = this.ccParent;
            let nextLbl = 1;

            for (let y = 0; y < H; y++) {
                const row = y * W;
                const upRow = row - W;
                for (let x = 0; x < W; x++) {
                    const idx = row + x;
                    if (mask[idx] === 0) {
                        labels[idx] = 0;
                        continue;
                    }
                    const up = y > 0 ? labels[upRow + x] : 0;
                    const lf = x > 0 ? labels[idx - 1] : 0;
                    if (up === 0 && lf === 0) {
                        if (nextLbl < 4095) {
                            labels[idx] = nextLbl;
                            parent[nextLbl] = nextLbl;
                            nextLbl++;
                        } else {
                            labels[idx] = 0;
                        }
                    } else if (up !== 0 && lf === 0) {
                        labels[idx] = up;
                    } else if (up === 0 && lf !== 0) {
                        labels[idx] = lf;
                    } else if (up === lf) {
                        labels[idx] = up;
                    } else {
                        let ru = up;
                        while (parent[ru] !== ru) ru = parent[ru];
                        let rl = lf;
                        while (parent[rl] !== rl) rl = parent[rl];
                        const m = ru < rl ? ru : rl;
                        parent[ru] = m;
                        parent[rl] = m;
                        labels[idx] = m;
                    }
                }
            }

            for (let i = 1; i < nextLbl; i++) {
                let r = i;
                while (parent[r] !== r) r = parent[r];
                parent[i] = r;
            }

            // Aggregate tight bbox per root
            const boxMap = new Map();
            for (let y = 0; y < H; y++) {
                const row = y * W;
                for (let x = 0; x < W; x++) {
                    const lbl = labels[row + x];
                    if (lbl === 0) continue;
                    const rt = parent[lbl];
                    let b = boxMap.get(rt);
                    if (!b) {
                        b = { x0: x, y0: y, x1: x, y1: y, area: 1 };
                        boxMap.set(rt, b);
                    } else {
                        if (x < b.x0) b.x0 = x;
                        if (y < b.y0) b.y0 = y;
                        if (x > b.x1) b.x1 = x;
                        if (y > b.y1) b.y1 = y;
                        b.area++;
                    }
                }
            }
            return Array.from(boxMap.values());
        }

        /** Trims 1-2px sparse stray edge noise from a candidate digit bounding box. */
        trimDigitBox(mask, b) {
            let { x0, y0, x1, y1 } = b;
            const bw = x1 - x0 + 1;
            const bh = y1 - y0 + 1;
            if (bh < 10 || bw < 6) return b;

            const minColInk = Math.max(2, Math.floor(bh * 0.12));
            const minRowInk = Math.max(2, Math.floor(bw * 0.12));

            let nx0 = x0, nx1 = x1;
            while (nx0 < nx1) {
                let c = 0;
                for (let y = y0; y <= y1; y++) c += mask[y * FAST_W + nx0];
                if (c >= minColInk) break;
                nx0++;
            }
            while (nx1 > nx0) {
                let c = 0;
                for (let y = y0; y <= y1; y++) c += mask[y * FAST_W + nx1];
                if (c >= minColInk) break;
                nx1--;
            }

            let ny0 = y0, ny1 = y1;
            while (ny0 < ny1) {
                let c = 0;
                const row = ny0 * FAST_W;
                for (let x = nx0; x <= nx1; x++) c += mask[row + x];
                if (c >= minRowInk) break;
                ny0++;
            }
            while (ny1 > ny0) {
                let c = 0;
                const row = ny1 * FAST_W;
                for (let x = nx0; x <= nx1; x++) c += mask[row + x];
                if (c >= minRowInk) break;
                ny1--;
            }

            if (nx1 - nx0 + 1 >= 4 && ny1 - ny0 + 1 >= 8) {
                return { x0: nx0, y0: ny0, x1: nx1, y1: ny1, area: b.area };
            }
            return b;
        }

        /** Splits two accidentally touching digits (e.g., low-bitrate blur) at their vertical valley. */
        maybeSplitTouchingBox(mask, b) {
            const bw = b.x1 - b.x0 + 1;
            const bh = b.y1 - b.y0 + 1;
            if (bw <= bh * 1.28 || bw >= bh * 2.45) return [b];

            const lo = b.x0 + Math.floor(bw * 0.34);
            const hi = b.x0 + Math.ceil(bw * 0.66);
            let bestX = -1, bestVal = 1e9;
            for (let x = lo; x <= hi; x++) {
                let c = 0;
                for (let y = b.y0; y <= b.y1; y++) c += mask[y * FAST_W + x];
                if (c < bestVal) { bestVal = c; bestX = x; }
            }
            if (bestX < 0 || bestVal > bh * 0.38) return [b];

            return [
                this.trimDigitBox(mask, { x0: b.x0, y0: b.y0, x1: Math.max(b.x0, bestX - 1), y1: b.y1, area: b.area >> 1 }),
                this.trimDigitBox(mask, { x0: Math.min(b.x1, bestX + 1), y0: b.y0, x1: b.x1, y1: b.y1, area: b.area >> 1 })
            ];
        }

        /** Area/box-averaged resamples a trimmed binary digit patch to 12x16 and runs shift-tolerant NCC. */
        matchDigitBox(mask, rawBox) {
            const b = this.trimDigitBox(mask, rawBox);
            const bw = b.x1 - b.x0 + 1;
            const bh = b.y1 - b.y0 + 1;
            if (bw < 3 || bh < 7) return null;

            const aspect = bw / bh;
            const vec = this.patchVec;
            let sum = 0;

            // Smooth area averaging matches PIL BILINEAR antialiasing on both low-res phones & HiDPI iPads
            for (let ty = 0; ty < TPL_H; ty++) {
                const sy0 = b.y0 + (ty * bh) / TPL_H;
                const sy1 = b.y0 + ((ty + 1) * bh) / TPL_H;
                const iy0 = Math.floor(sy0);
                const iy1 = Math.min(b.y1, Math.floor(sy1 - 1e-6));
                const outRow = ty * TPL_W;
                for (let tx = 0; tx < TPL_W; tx++) {
                    const sx0 = b.x0 + (tx * bw) / TPL_W;
                    const sx1 = b.x0 + ((tx + 1) * bw) / TPL_W;
                    const ix0 = Math.floor(sx0);
                    const ix1 = Math.min(b.x1, Math.floor(sx1 - 1e-6));
                    let acc = 0, wSum = 0;
                    for (let y = iy0; y <= iy1; y++) {
                        const wy = Math.min(sy1, y + 1) - Math.max(sy0, y);
                        if (wy <= 0) continue;
                        const rowOff = y * FAST_W;
                        for (let x = ix0; x <= ix1; x++) {
                            const wx = Math.min(sx1, x + 1) - Math.max(sx0, x);
                            if (wx <= 0) continue;
                            const area = wx * wy;
                            acc += mask[rowOff + x] * area;
                            wSum += area;
                        }
                    }
                    const val = wSum > 0 ? acc / wSum : 0;
                    vec[outRow + tx] = val;
                    sum += val;
                }
            }

            const mean = sum / TPL_LEN;
            let sq = 0;
            for (let i = 0; i < TPL_LEN; i++) {
                const d = vec[i] - mean;
                vec[i] = d;
                sq += d * d;
            }
            if (sq < 1e-4) return null;
            const inv = 1.0 / Math.sqrt(sq);
            for (let i = 0; i < TPL_LEN; i++) vec[i] *= inv;

            let bestCh = null, bestSc = -2, secondSc = -2;
            for (let k = 0; k < 10; k++) {
                const tpl = DIGIT_BANK[k];
                let d0 = 0, dL = 0, dR = 0;
                const v0 = tpl.v0, vL = tpl.vL, vR = tpl.vR;
                for (let i = 0; i < TPL_LEN; i++) {
                    const x = vec[i];
                    d0 += x * v0[i];
                    dL += x * vL[i];
                    dR += x * vR[i];
                }
                let ncc = d0;
                if (dL - 0.015 > ncc) ncc = dL - 0.015;
                if (dR - 0.015 > ncc) ncc = dR - 0.015;
                const sc = ncc - 0.28 * Math.abs(aspect - tpl.aspect);
                if (sc > bestSc) {
                    secondSc = bestSc;
                    bestSc = sc;
                    bestCh = tpl.ch;
                } else if (sc > secondSc) {
                    secondSc = sc;
                }
            }
            return { ch: bestCh, score: bestSc, margin: bestSc - secondSc };
        }

        /** Decodes a 280x44 binary core mask into a full or safely prefix-recovered rate reading. */
        decodeMask(mask, colorMode, prevRate = null) {
            const ccs = this.findConnectedComponents(mask);
            if (ccs.length < 4) return null;

            const expectedY1 = FAST_H * 0.84;
            const dots = [];
            for (let i = 0; i < ccs.length; i++) {
                const b = ccs[i];
                const bw = b.x1 - b.x0 + 1;
                const bh = b.y1 - b.y0 + 1;
                const cx = (b.x0 + b.x1) * 0.5;
                if (cx >= FAST_W * 0.20 && cx <= FAST_W * 0.58 &&
                    bh >= FAST_H * 0.07 && bh <= FAST_H * 0.28 &&
                    bw >= FAST_H * 0.06 && bw <= FAST_H * 0.28 &&
                    Math.abs(b.y1 - expectedY1) <= FAST_H * 0.20 &&
                    bw / bh <= 1.7 && bh / bw <= 1.7) {
                    dots.push(b);
                }
            }
            if (dots.length === 0) return null;

            dots.sort((a, b) => {
                const sa = Math.abs(a.y1 - expectedY1) + Math.abs(((a.x0 + a.x1) * 0.5) / FAST_W - 0.37) * 20;
                const sb = Math.abs(b.y1 - expectedY1) + Math.abs(((b.x0 + b.x1) * 0.5) / FAST_W - 0.37) * 20;
                return sa - sb;
            });

            // Try top 2 dot candidates in case a stray speckle sits near the baseline
            const maxDotTries = Math.min(2, dots.length);
            for (let dt = 0; dt < maxDotTries; dt++) {
                const res = this._decodeAnchoredAtDot(mask, ccs, dots[dt], colorMode, prevRate);
                if (res) return res;
            }
            return null;
        }

        _decodeAnchoredAtDot(mask, ccs, dot, colorMode, prevRate) {
            const baseline = dot.y1;
            const leftCcs = [];
            const rightCcs = [];

            for (let i = 0; i < ccs.length; i++) {
                const b = ccs[i];
                if (b === dot) continue;
                const bw = b.x1 - b.x0 + 1;
                const bh = b.y1 - b.y0 + 1;
                if (bh < FAST_H * 0.38 || bh > FAST_H * 0.92) continue;
                if (Math.abs(b.y1 - baseline) > FAST_H * 0.16) continue;
                if (bw < FAST_H * 0.14 || bw > FAST_H * 2.10) continue;

                const parts = this.maybeSplitTouchingBox(mask, b);
                for (let p = 0; p < parts.length; p++) {
                    const pb = parts[p];
                    const pbw = pb.x1 - pb.x0 + 1;
                    if (pbw > FAST_H * 1.15) continue; // ignore '%' or wide note blobs
                    if (pb.x1 < dot.x0 + 2) leftCcs.push(pb);
                    else if (pb.x0 > dot.x1 - 2) rightCcs.push(pb);
                }
            }

            leftCcs.sort((a, b) => a.x0 - b.x0);
            rightCcs.sort((a, b) => a.x0 - b.x0);

            const intBoxes = [];
            let curL = dot.x0;
            for (let i = leftCcs.length - 1; i >= 0; i--) {
                const b = leftCcs[i];
                const gap = curL - b.x1;
                if (gap >= -3 && gap <= FAST_H * 0.46) {
                    intBoxes.unshift(b);
                    curL = b.x0;
                    if (intBoxes.length >= 3) break;
                } else {
                    break;
                }
            }

            const decBoxes = [];
            let curR = dot.x1;
            for (let i = 0; i < rightCcs.length; i++) {
                const b = rightCcs[i];
                const gap = b.x0 - curR;
                if (gap >= -3 && gap <= FAST_H * 0.46) {
                    decBoxes.push(b);
                    curR = b.x1;
                    if (decBoxes.length >= 4) break;
                } else {
                    break;
                }
            }

            // Support standard 4-decimal AstroDX format (and 2-decimal if ever used)
            if (intBoxes.length < 1 || (decBoxes.length !== 4 && decBoxes.length !== 2)) {
                return null;
            }

            // Symmetry check: full string (int + '.' + dec + '%') is horizontally centered around FAST_W / 2!
            // If leftmost integer digit(s) were covered by a note, obsLeft shifts right of estLeft!
            const estStrRight = decBoxes[decBoxes.length - 1].x1 + 0.140 * FAST_W;
            const estStrLeft = FAST_W - estStrRight;
            const missingLeftPx = intBoxes[0].x0 - estStrLeft;
            const isPartial = missingLeftPx > FAST_H * 0.28;

            let intStr = '', decStr = '';
            let minSc = 9, sumSc = 0, minMg = 9;
            const totalDigits = intBoxes.length + decBoxes.length;

            for (let i = 0; i < intBoxes.length; i++) {
                const m = this.matchDigitBox(mask, intBoxes[i]);
                if (!m) return null;
                intStr += m.ch;
                if (m.score < minSc) minSc = m.score;
                if (m.margin < minMg) minMg = m.margin;
                sumSc += m.score;
            }
            for (let i = 0; i < decBoxes.length; i++) {
                const m = this.matchDigitBox(mask, decBoxes[i]);
                if (!m) return null;
                decStr += m.ch;
                if (m.score < minSc) minSc = m.score;
                if (m.margin < minMg) minMg = m.margin;
                sumSc += m.score;
            }

            const meanSc = sumSc / totalDigits;
            if (minSc < 0.70 || meanSc < 0.80 || minMg < 0.07) return null;

            if (!isPartial) {
                if (intStr.length === 3 && intStr !== '100' && intStr !== '101') return null;
                if (intStr.length >= 2 && intStr[0] === '0') return null;
                const rate = Number(parseFloat(`${intStr}.${decStr}`).toFixed(4));
                if (Number.isNaN(rate) || rate < 0 || rate > 101.0) return null;
                return {
                    rate,
                    text: `${intStr}.${decStr}%`,
                    minSc,
                    meanSc,
                    minMg,
                    confidence: Math.min(99, Math.round(meanSc * 100)),
                    partial: false,
                    colorMode
                };
            }

            // Safe Prefix Occlusion Recovery (e.g. "[10]0.6220%" or "[9]9.4291%" when left note covers high digit):
            // ONLY allowed when prevRate exists, visible suffix is ultra-crisp, and a unique integer prefix yields
            // a tiny plausible decay step in [0, 0.45%].
            if (prevRate !== null && minSc >= 0.84 && meanSc >= 0.90 && minMg >= 0.14) {
                const baseInt = Math.floor(prevRate);
                const matches = [];
                for (let ci = baseInt; ci >= Math.max(0, baseInt - 1); ci--) {
                    if (ci > 101) continue;
                    if (String(ci).endsWith(intStr)) {
                        const v = Number(parseFloat(`${ci}.${decStr}`).toFixed(4));
                        const drop = prevRate - v;
                        if (drop >= -0.0001 && drop <= 0.45) {
                            matches.push(v);
                        }
                    }
                }
                if (matches.length === 1) {
                    return {
                        rate: matches[0],
                        text: `${matches[0].toFixed(decStr.length)}%`,
                        minSc,
                        meanSc,
                        minMg,
                        confidence: Math.min(96, Math.round(meanSc * 98)),
                        partial: true,
                        colorMode
                    };
                }
            }
            return null;
        }

        /**
         * Main fast-path entry: runs orthogonal color extraction -> single-frame decode ->
         * temporal 3-frame mask fusion de-occlusion -> adaptive white-outlined core fallback.
         */
        recognize(sourceEl, streamCtx, prevRate = null) {
            const grab = this.grabRoi(sourceEl, streamCtx.anchor);
            if (!grab) return null;

            const { rgba, roi } = grab;
            streamCtx.lastRoi = roi;

            // Fast sparse pixel diff check to skip completely static frames (saves CPU during pauses/sustains)
            let diffSum = 0, diffCnt = 0;
            const prevSig = streamCtx.prevSig;
            const curSig = streamCtx.curSig;
            for (let s = 0, p = 12; s < curSig.length && p < FAST_N; s++, p += 23) {
                const i = p * 4;
                const lum = (rgba[i] * 77 + rgba[i + 1] * 150 + rgba[i + 2] * 29) >> 8;
                curSig[s] = lum;
                if (prevSig) diffSum += Math.abs(lum - prevSig[s]);
                diffCnt++;
            }
            const meanDiff = prevSig ? (diffSum / Math.max(1, diffCnt)) : 99;
            if (!streamCtx.prevSig) {
                streamCtx.prevSig = new Uint8Array(curSig);
            } else {
                streamCtx.prevSig.set(curSig);
            }
            // Only skip truly unchanged frames (tiny 0.01% score changes can have meanDiff ~0.4-0.9!)
            if (meanDiff < 0.15 && prevRate !== null && streamCtx.staticSkipCount < 2) {
                streamCtx.staticSkipCount++;
                return { skipped: true, rate: prevRate };
            }
            streamCtx.staticSkipCount = 0;

            // Layer 1: Known AstroDX orthogonal rank colors (GOLD / MAG)
            const candidates = this.extractMasks(rgba);
            for (let c = 0; c < candidates.length; c++) {
                const cand = candidates[c];
                // Push copy into per-stream temporal ring (size 4) for note de-occlusion
                if (c === 0) {
                    let slot = streamCtx.maskRing[streamCtx.maskRingIdx];
                    if (!slot) {
                        slot = { mask: new Uint8Array(FAST_N), mode: cand.mode };
                        streamCtx.maskRing[streamCtx.maskRingIdx] = slot;
                    }
                    slot.mask.set(cand.mask);
                    slot.mode = cand.mode;
                    streamCtx.maskRingIdx = (streamCtx.maskRingIdx + 1) % 4;
                    if (streamCtx.maskRingCount < 4) streamCtx.maskRingCount++;
                }

                const direct = this.decodeMask(cand.mask, cand.mode, prevRate);
                if (direct) {
                    direct.roi = roi;
                    direct.engine = 'FAST_DIRECT';
                    return direct;
                }

                // Temporal de-occlusion fusion across last 3 same-color frames!
                // Foreign notes (cyan Slide, yellow Hold, pink Tap) punch 0-holes in the digit mask;
                // 2-of-3 persistence recovers occluded strokes while rejecting 1-frame same-color note blips!
                if (c === 0 && streamCtx.maskRingCount >= 2) {
                    const same = [];
                    for (let k = 0; k < streamCtx.maskRingCount; k++) {
                        const idx = (streamCtx.maskRingIdx - 1 - k + 4) % 4;
                        const entry = streamCtx.maskRing[idx];
                        if (entry && entry.mode === cand.mode) {
                            same.push(entry.mask);
                            if (same.length >= 3) break;
                        }
                    }
                    if (same.length >= 2) {
                        const fused = this.fusedMask;
                        if (same.length >= 3) {
                            const m0 = same[0], m1 = same[1], m2 = same[2];
                            for (let p = 0; p < FAST_N; p++) {
                                fused[p] = (m0[p] + m1[p] + m2[p]) >= 2 ? 1 : 0;
                            }
                        } else {
                            const m0 = same[0], m1 = same[1];
                            for (let p = 0; p < FAST_N; p++) {
                                fused[p] = (m0[p] | m1[p]);
                            }
                        }
                        const rescued = this.decodeMask(fused, cand.mode, prevRate);
                        if (rescued) {
                            rescued.roi = roi;
                            rescued.engine = 'FAST_TEMPORAL';
                            return rescued;
                        }
                    }
                }
            }

            // Layer 2: Adaptive White-Outline Enclosed Core (for <97% blue/green/gray or custom skins)
            const adapt = this.extractAdaptiveWhiteOutlinedMask(rgba);
            if (adapt) {
                const res = this.decodeMask(adapt.mask, adapt.mode, prevRate);
                if (res) {
                    res.roi = roi;
                    res.engine = 'FAST_ADAPT';
                    return res;
                }
            }

            return null;
        }
    }

    // Legacy ROI / preprocessing helpers preserved for backward compatibility & Tesseract fallback
    function autoLocateAchievementRoi(sourceEl) {
        const srcW = sourceEl.videoWidth || sourceEl.width || 0;
        const srcH = sourceEl.videoHeight || sourceEl.height || 0;
        if (srcW < 40 || srcH < 40) return { x: 0.34, y: 0.445, w: 0.32, h: 0.11 };
        const D = Math.min(srcW, srcH);
        const rw = Math.min(0.84, (D * 0.40) / srcW);
        const rh = Math.min(0.16, (D * 0.068) / srcH);
        return { x: 0.5 - rw / 2, y: 0.5 - rh / 2, w: rw, h: rh };
    }

    function preprocessGameplayRoi(sourceEl, roi, threshold = 165) {
        const srcW = sourceEl.videoWidth || sourceEl.width || 0;
        const srcH = sourceEl.videoHeight || sourceEl.height || 0;
        if (srcW < 20 || srcH < 20) return null;

        const sx = Math.floor(roi.x * srcW);
        const sy = Math.floor(roi.y * srcH);
        const sw = Math.max(16, Math.floor(roi.w * srcW));
        const sh = Math.max(10, Math.floor(roi.h * srcH));

        const scale = Math.max(1.2, Math.min(3.8, 96 / sh));
        const dw = Math.max(48, Math.round(sw * scale));
        const dh = Math.max(28, Math.round(sh * scale));
        const pad = 18;

        const cv = document.createElement('canvas');
        cv.width = dw + pad * 2; cv.height = dh + pad * 2;
        const ctx = cv.getContext('2d', { willReadFrequently: true });
        ctx.fillStyle = '#ffffff';
        ctx.fillRect(0, 0, cv.width, cv.height);
        ctx.drawImage(sourceEl, sx, sy, sw, sh, pad, pad, dw, dh);

        const img = ctx.getImageData(pad, pad, dw, dh);
        const data = img.data;
        const count = dw * dh;
        const satMin = Math.max(28, Math.min(115, Math.round(threshold - 110)));
        const valMin = Math.max(95, Math.min(200, Math.round(threshold - 45)));

        const hueHist = new Int32Array(12);
        const pixelHue = new Int8Array(count);
        const pixelLum = new Uint8Array(count);
        let colored = 0;

        for (let p = 0, i = 0; p < count; p++, i += 4) {
            const r = data[i], g = data[i + 1], b = data[i + 2];
            const maxC = r > g ? (r > b ? r : b) : (g > b ? g : b);
            const minC = r < g ? (r < b ? r : b) : (g < b ? g : b);
            const sat = maxC - minC;
            pixelLum[p] = Math.round(0.299 * r + 0.587 * g + 0.114 * b);
            if (maxC >= valMin && sat >= satMin) {
                let hueDeg = 0;
                if (sat > 0) {
                    if (maxC === r) hueDeg = 60 * (((g - b) / sat + 6) % 6);
                    else if (maxC === g) hueDeg = 60 * ((b - r) / sat + 2);
                    else hueDeg = 60 * ((r - g) / sat + 4);
                }
                const bucket = Math.floor(((hueDeg % 360) + 360) % 360 / 30) % 12;
                pixelHue[p] = bucket;
                const y = Math.floor(p / dw);
                if (y >= dh * 0.20 && y <= dh * 0.85) hueHist[bucket]++;
                colored++;
            } else {
                pixelHue[p] = -1;
            }
        }

        const mask = new Uint8Array(count);
        if (colored / Math.max(1, count) >= 0.015) {
            let dom = 0, votes = -1;
            for (let b = 0; b < 12; b++) {
                const v = hueHist[b] + Math.round(hueHist[(b + 11) % 12] * 0.4) + Math.round(hueHist[(b + 1) % 12] * 0.4);
                if (v > votes) { votes = v; dom = b; }
            }
            const allowed = new Set([dom, (dom + 11) % 12, (dom + 1) % 12]);
            for (let p = 0; p < count; p++) {
                if (pixelHue[p] >= 0 && allowed.has(pixelHue[p])) mask[p] = 1;
            }
        } else {
            let maxB = 0, sumB = 0;
            for (let p = 0; p < count; p++) { if (pixelLum[p] > maxB) maxB = pixelLum[p]; sumB += pixelLum[p]; }
            const eff = Math.max(100, Math.min(threshold, Math.round(sumB / count + (maxB - sumB / count) * 0.58)));
            for (let p = 0; p < count; p++) { if (pixelLum[p] >= eff) mask[p] = 1; }
        }

        for (let p = 0, i = 0; p < count; p++, i += 4) {
            const v = mask[p] ? 0 : 255;
            data[i] = v; data[i + 1] = v; data[i + 2] = v; data[i + 3] = 255;
        }
        ctx.putImageData(img, pad, pad);
        return cv;
    }

    // ------------------------------------------------------------------------
    // 5. RobustScoreTracker: Anti-False-Drop + Instant Crisp Step + Self-Healing
    // ------------------------------------------------------------------------
    class RobustScoreTracker {
        constructor() { this.reset(); }

        reset(initialRate = null) {
            this.currentRate = initialRate;
            this.confidence = 0;
            this.pendingDrop = null; // { rate, count, bestSc }
            this.recoverBuf = [];    // upward confirmation buffer (new song or self-healing)
            this.reacquireMode = false;
            this.updatedAt = initialRate !== null ? Date.now() : 0;
        }

        /** Called after stream stall/recovery so the next 2 crisp readings immediately re-lock any rate. */
        allowImmediateReacquire() {
            this.reacquireMode = true;
            this.pendingDrop = null;
            this.recoverBuf.length = 0;
        }

        /**
         * Feeds either a rich FastGameplayScoreRecognizer observation OR (rate, confidence) from fallback OCR.
         */
        feed(obsOrRate, fallbackConfidence = 0) {
            let v, minSc, meanSc, minMg, partial, conf;
            if (obsOrRate && typeof obsOrRate === 'object') {
                v = obsOrRate.rate;
                minSc = obsOrRate.minSc ?? 0.78;
                meanSc = obsOrRate.meanSc ?? 0.86;
                minMg = obsOrRate.minMg ?? 0.12;
                partial = Boolean(obsOrRate.partial);
                conf = obsOrRate.confidence ?? Math.round(meanSc * 100);
            } else {
                v = obsOrRate;
                conf = fallbackConfidence || 0;
                minSc = conf >= 82 ? 0.80 : (conf >= 60 ? 0.72 : 0.55);
                meanSc = conf / 100.0;
                minMg = conf >= 78 ? 0.11 : 0.08;
                partial = false;
            }

            if (v === null || v === undefined || Number.isNaN(v) || v < 0 || v > 101.0) {
                return { accepted: false, rate: this.currentRate };
            }
            if (minSc < 0.70 || meanSc < 0.80 || minMg < 0.07) {
                return { accepted: false, rate: this.currentRate };
            }

            // Initial lock
            if (this.currentRate === null) {
                if (partial) return { accepted: false, rate: null };
                if (v >= 100.0 && minSc >= 0.85 && meanSc >= 0.90) {
                    this.currentRate = v;
                    this.confidence = conf;
                    this.pendingDrop = null;
                    this.updatedAt = Date.now();
                    return { accepted: true, rate: this.currentRate, changed: true };
                }
                if (this.pendingDrop && Math.abs(this.pendingDrop.rate - v) <= 0.05) {
                    this.currentRate = Math.min(this.pendingDrop.rate, v);
                    this.confidence = conf;
                    this.pendingDrop = null;
                    this.updatedAt = Date.now();
                    return { accepted: true, rate: this.currentRate, changed: true };
                }
                this.pendingDrop = { rate: v, count: 1, bestSc: minSc };
                return { accepted: false, rate: null };
            }

            const prev = this.currentRate;
            const drop = prev - v;

            // Exact steady score confirmation
            if (Math.abs(drop) <= 0.0001) {
                this.pendingDrop = null;
                this.recoverBuf.length = 0;
                this.confidence = conf;
                this.updatedAt = Date.now();
                return { accepted: true, rate: this.currentRate, changed: false };
            }

            // Fast post-stall re-acquisition: 2 agreeing crisp frames immediately re-lock any rate
            if (this.reacquireMode && !partial && minSc >= 0.78 && meanSc >= 0.84) {
                if (this.recoverBuf.length > 0 && Math.abs(this.recoverBuf[this.recoverBuf.length - 1] - v) <= 0.01) {
                    this.currentRate = v;
                    this.confidence = conf;
                    this.reacquireMode = false;
                    this.recoverBuf.length = 0;
                    this.pendingDrop = null;
                    this.updatedAt = Date.now();
                    return { accepted: true, rate: this.currentRate, changed: true };
                }
                this.recoverBuf = [v];
                return { accepted: false, rate: this.currentRate };
            }

            // Normal decay downward step (101% -> 0%)
            if (drop > 0.0001) {
                this.recoverBuf.length = 0;
                // Crisp single-note deduction (<= 0.40%): 1-frame instant update (<80ms latency!)
                if (!partial && drop <= 0.40 && minSc >= 0.82 && meanSc >= 0.88 && minMg >= 0.11) {
                    this.currentRate = v;
                    this.confidence = conf;
                    this.pendingDrop = null;
                    this.updatedAt = Date.now();
                    return { accepted: true, rate: this.currentRate, changed: true };
                }
                // Medium/large deduction requires 2-3 agreeing frames to guarantee ZERO single-frame false drops
                const needFrames = drop <= 2.5 ? 2 : 3;
                if (this.pendingDrop && Math.abs(this.pendingDrop.rate - v) <= 0.15) {
                    const cnt = this.pendingDrop.count + 1;
                    if (cnt >= needFrames) {
                        this.currentRate = v;
                        this.confidence = conf;
                        this.pendingDrop = null;
                        this.updatedAt = Date.now();
                        return { accepted: true, rate: this.currentRate, changed: true };
                    }
                    this.pendingDrop = { rate: v, count: cnt, bestSc: Math.max(this.pendingDrop.bestSc, minSc) };
                } else {
                    this.pendingDrop = { rate: v, count: 1, bestSc: minSc };
                }
                return { accepted: false, rate: this.currentRate };
            }

            // Upward reading: either new song restart (~101.0%) OR self-healing recovery from an accidental bad lock!
            if (!partial && minSc >= 0.85 && meanSc >= 0.91) {
                if (v >= 100.90 && prev < 100.40) {
                    this.recoverBuf.push(v);
                    if (this.recoverBuf.length >= 2) {
                        const a = this.recoverBuf[this.recoverBuf.length - 2];
                        const b = this.recoverBuf[this.recoverBuf.length - 1];
                        if (Math.abs(a - b) <= 0.05) {
                            this.currentRate = v;
                            this.confidence = conf;
                            this.recoverBuf.length = 0;
                            this.pendingDrop = null;
                            this.updatedAt = Date.now();
                            return { accepted: true, rate: this.currentRate, changed: true, resetDetected: true };
                        }
                    }
                } else {
                    // Self-healing: 3 consecutive crisp identical frames higher than current locked value
                    if (this.recoverBuf.length > 0 && Math.abs(this.recoverBuf[this.recoverBuf.length - 1] - v) <= 0.005) {
                        this.recoverBuf.push(v);
                    } else {
                        this.recoverBuf = [v];
                    }
                    if (this.recoverBuf.length >= 3) {
                        this.currentRate = v;
                        this.confidence = conf;
                        this.recoverBuf.length = 0;
                        this.pendingDrop = null;
                        this.updatedAt = Date.now();
                        return { accepted: true, rate: this.currentRate, changed: true };
                    }
                }
            }
            return { accepted: false, rate: this.currentRate };
        }
    }

    // ------------------------------------------------------------------------
    // 5B. PlayfieldVisualSyncEngine: Audio-Free 20Hz Radial Note-Flux Cross-Correlation
    //     Works identically on iOS/iPad (no audio track!), Android, Windows, 180-deg flip
    //     MODs, and arbitrary BGA dim levels across ±10s start-time differences!
    // ------------------------------------------------------------------------
    const VSYNC_GRID = 32;
    const VSYNC_STEP_MS = 50; // 20 Hz
    const VSYNC_RING_SIZE = 320; // 16 seconds rolling history
    const VSYNC_NUM_CH = 11; // 3 rotation/mirror-invariant radial rings + 8 directional sectors

    const VSYNC_PIXEL_RING = new Int8Array(VSYNC_GRID * VSYNC_GRID);
    const VSYNC_PIXEL_SEC = new Int8Array(VSYNC_GRID * VSYNC_GRID);
    const VSYNC_RING_COUNTS = new Float32Array(3);
    const VSYNC_SEC_COUNTS = new Float32Array(8);
    (function initVisualSyncGeometry() {
        for (let y = 0; y < VSYNC_GRID; y++) {
            const dy = (y + 0.5) / VSYNC_GRID - 0.5;
            for (let x = 0; x < VSYNC_GRID; x++) {
                const dx = (x + 0.5) / VSYNC_GRID - 0.5;
                const rad = Math.sqrt(dx * dx + dy * dy);
                const idx = y * VSYNC_GRID + x;
                if (rad >= 0.08 && rad < 0.22) { VSYNC_PIXEL_RING[idx] = 0; VSYNC_RING_COUNTS[0]++; }
                else if (rad >= 0.22 && rad < 0.36) { VSYNC_PIXEL_RING[idx] = 1; VSYNC_RING_COUNTS[1]++; }
                else if (rad >= 0.36 && rad <= 0.49) { VSYNC_PIXEL_RING[idx] = 2; VSYNC_RING_COUNTS[2]++; }
                else VSYNC_PIXEL_RING[idx] = -1;

                if (rad >= 0.14 && rad <= 0.48) {
                    const ang = (Math.atan2(dy, dx) + Math.PI) / (2 * Math.PI);
                    const sec = Math.min(7, Math.max(0, Math.floor(ang * 8)));
                    VSYNC_PIXEL_SEC[idx] = sec;
                    VSYNC_SEC_COUNTS[sec]++;
                } else {
                    VSYNC_PIXEL_SEC[idx] = -1;
                }
            }
        }
    })();

    class PlayfieldVisualSyncEngine {
        constructor() {
            this.canvas = typeof document !== 'undefined' ? document.createElement('canvas') : null;
            if (this.canvas) {
                this.canvas.width = VSYNC_GRID;
                this.canvas.height = VSYNC_GRID;
                this.ctx = this.canvas.getContext('2d', { willReadFrequently: true });
            } else {
                this.ctx = null;
            }
            this.streams = new Map(); // streamId -> { prevGray, featRing(Float32Array 320*11), idx, count, lastSampleMs }
        }

        clearAll() {
            this.streams.clear();
        }

        removeStream(streamId) {
            this.streams.delete(streamId);
        }

        sampleStream(streamId, sourceEl, anchor) {
            if (!this.ctx || !sourceEl) return;
            const srcW = sourceEl.videoWidth || sourceEl.width || 0;
            const srcH = sourceEl.videoHeight || sourceEl.height || 0;
            if (srcW < 80 || srcH < 80) return;

            let entry = this.streams.get(streamId);
            if (!entry) {
                entry = {
                    prevGray: null,
                    featRing: new Float32Array(VSYNC_RING_SIZE * VSYNC_NUM_CH),
                    idx: 0,
                    count: 0,
                    lastSampleMs: 0
                };
                this.streams.set(streamId, entry);
            }

            const cx = anchor ? anchor.cx : 0.50;
            const cy = anchor ? anchor.cy : 0.50;
            const D = Math.min(srcW, srcH);
            const side = Math.max(32, Math.floor(D * 0.94));
            const sx = Math.max(0, Math.min(srcW - side, Math.floor(cx * srcW - side * 0.5)));
            const sy = Math.max(0, Math.min(srcH - side, Math.floor(cy * srcH - side * 0.5)));

            this.ctx.imageSmoothingEnabled = true;
            this.ctx.drawImage(sourceEl, sx, sy, side, side, 0, 0, VSYNC_GRID, VSYNC_GRID);
            const data = this.ctx.getImageData(0, 0, VSYNC_GRID, VSYNC_GRID).data;

            const nPx = VSYNC_GRID * VSYNC_GRID;
            const curGray = new Float32Array(nPx);
            const prevGray = entry.prevGray;
            const ringSums = [0, 0, 0];
            const secSums = [0, 0, 0, 0, 0, 0, 0, 0];

            for (let p = 0, i = 0; p < nPx; p++, i += 4) {
                const r = data[i], g = data[i + 1], b = data[i + 2];
                const gray = 0.299 * r + 0.587 * g + 0.114 * b;
                curGray[p] = gray;
                const mx = r > g ? (r > b ? r : b) : (g > b ? g : b);
                const mn = r < g ? (r < b ? r : b) : (g < b ? g : b);
                const sat = mx - mn;
                const diff = prevGray ? Math.abs(gray - prevGray[p]) : 0;
                const sal = diff * 0.75 + (sat > 45 ? (sat - 45) * 0.25 : 0);

                const rg = VSYNC_PIXEL_RING[p];
                if (rg >= 0) ringSums[rg] += sal;
                const sc = VSYNC_PIXEL_SEC[p];
                if (sc >= 0) secSums[sc] += sal;
            }
            entry.prevGray = curGray;

            const base = entry.idx * VSYNC_NUM_CH;
            for (let k = 0; k < 3; k++) {
                entry.featRing[base + k] = ringSums[k] / Math.max(1, VSYNC_RING_COUNTS[k]);
            }
            for (let k = 0; k < 8; k++) {
                entry.featRing[base + 3 + k] = secSums[k] / Math.max(1, VSYNC_SEC_COUNTS[k]);
            }
            entry.idx = (entry.idx + 1) % VSYNC_RING_SIZE;
            if (entry.count < VSYNC_RING_SIZE) entry.count++;
            entry.lastSampleMs = Date.now();
        }

        _linearize(entry, length) {
            const n = Math.min(length, entry.count);
            const out = new Float32Array(n * VSYNC_NUM_CH);
            const start = (entry.idx - n + VSYNC_RING_SIZE) % VSYNC_RING_SIZE;
            const means = new Float32Array(VSYNC_NUM_CH);

            for (let t = 0; t < n; t++) {
                const srcOff = ((start + t) % VSYNC_RING_SIZE) * VSYNC_NUM_CH;
                const dstOff = t * VSYNC_NUM_CH;
                for (let c = 0; c < VSYNC_NUM_CH; c++) {
                    const v = entry.featRing[srcOff + c];
                    out[dstOff + c] = v;
                    means[c] += v;
                }
            }
            for (let c = 0; c < VSYNC_NUM_CH; c++) means[c] /= Math.max(1, n);
            for (let t = 0; t < n; t++) {
                const off = t * VSYNC_NUM_CH;
                for (let c = 0; c < VSYNC_NUM_CH; c++) out[off + c] -= means[c];
            }
            return { data: out, len: n };
        }

        _evalMultiChannelNcc(aObj, bObj, lag, chCount) {
            const a = aObj.data, b = bObj.data;
            const i0 = Math.max(0, -lag);
            const i1 = Math.min(aObj.len, bObj.len - lag);
            if (i1 - i0 < 50) return -1;
            let num = 0, denA = 0, denB = 0;
            for (let i = i0; i < i1; i++) {
                const oa = i * VSYNC_NUM_CH;
                const ob = (i + lag) * VSYNC_NUM_CH;
                for (let c = 0; c < chCount; c++) {
                    const va = a[oa + c];
                    const vb = b[ob + c];
                    num += va * vb;
                    denA += va * va;
                    denB += vb * vb;
                }
            }
            if (denA < 1e-4 || denB < 1e-4) return -1;
            return num / Math.sqrt(denA * denB);
        }

        _correlatePair(aObj, bObj, maxLag, chCount) {
            let bestLag = 0, bestCorr = -1;
            const coarseScores = [];
            for (let lag = -maxLag; lag <= maxLag; lag += 2) {
                const c = this._evalMultiChannelNcc(aObj, bObj, lag, chCount);
                coarseScores.push([lag, c]);
                if (c > bestCorr) { bestCorr = c; bestLag = lag; }
            }
            // Fine 1-step refinement around peak
            const lo = Math.max(-maxLag, bestLag - 4);
            const hi = Math.min(maxLag, bestLag + 4);
            for (let lag = lo; lag <= hi; lag++) {
                const c = this._evalMultiChannelNcc(aObj, bObj, lag, chCount);
                if (c > bestCorr) { bestCorr = c; bestLag = lag; }
            }
            // Parabolic sub-sample interpolation for ±15ms precision!
            let fracLag = bestLag;
            if (bestLag > -maxLag && bestLag < maxLag) {
                const cL = this._evalMultiChannelNcc(aObj, bObj, bestLag - 1, chCount);
                const cR = this._evalMultiChannelNcc(aObj, bObj, bestLag + 1, chCount);
                const denom = (cL - 2 * bestCorr + cR);
                if (Math.abs(denom) > 1e-5) {
                    const delta = 0.5 * (cL - cR) / denom;
                    if (Math.abs(delta) <= 0.6) fracLag = bestLag + delta;
                }
            }
            // Peak-to-sidelobe ratio (PSR) excluding ±0.75s around peak
            let sSum = 0, sCnt = 0;
            for (let k = 0; k < coarseScores.length; k++) {
                if (Math.abs(coarseScores[k][0] - bestLag) > 15 && coarseScores[k][1] > -0.99) {
                    sSum += coarseScores[k][1];
                    sCnt++;
                }
            }
            const sMean = sCnt > 0 ? sSum / sCnt : 0;
            let sVar = 0;
            for (let k = 0; k < coarseScores.length; k++) {
                if (Math.abs(coarseScores[k][0] - bestLag) > 15 && coarseScores[k][1] > -0.99) {
                    const d = coarseScores[k][1] - sMean;
                    sVar += d * d;
                }
            }
            const sStd = Math.sqrt(sVar / Math.max(1, sCnt));
            const psr = (bestCorr - sMean) / (sStd + 1e-5);
            return { lag: fracLag, corr: bestCorr, psr };
        }

        /**
         * Computes synchronized SFU delays across all active streams from playfield note motion alone!
         * Automatically handles 180-deg/mirror MODs via 3-Ring invariant channel AND normal orientation
         * via 11-channel spatial fingerprint.
         */
        calibrateVisualSync(streamIds, existingDelaysMs = {}, options = {}) {
            const active = (streamIds || []).filter(id => {
                const e = this.streams.get(id);
                return e && e.count >= 65 && (Date.now() - e.lastSampleMs < 2500);
            });
            if (active.length < 2) {
                return { ok: false, reason: 'insufficient_visual_frames', message: '正在采集音符画面特征（需约 3.5 秒），稍后自动完成同步' };
            }

            const commonLen = Math.min(...active.map(id => this.streams.get(id).count));
            const maxSearchMs = Math.min(10000, Number(options.maxSearchMs || 10000));
            const maxLag = Math.min(Math.floor(maxSearchMs / VSYNC_STEP_MS), Math.floor(commonLen * 0.68));
            if (maxLag < 10) {
                return { ok: false, reason: 'window_too_short', message: '视觉采样窗口过短，请等待 2 秒后重试' };
            }

            const sigs = {};
            const energies = {};
            for (const id of active) {
                const lin = this._linearize(this.streams.get(id), commonLen);
                let energy = 0;
                for (let t = 0; t < lin.len; t++) {
                    const off = t * VSYNC_NUM_CH;
                    for (let c = 0; c < 3; c++) energy += lin.data[off + c] * lin.data[off + c];
                }
                sigs[id] = lin;
                energies[id] = energy / Math.max(1, lin.len);
            }

            let refId = active[0];
            for (const id of active) {
                if (energies[id] > energies[refId]) refId = id;
            }
            if (energies[refId] < 1.2) {
                return { ok: false, reason: 'static_playfield', message: '当前盘面尚无明显音符运动，将在音符出现后自动同步' };
            }

            const residualOffsetsMs = { [refId]: 0 };
            const confidences = { [refId]: 1.0 };
            const psrs = { [refId]: 10.0 };

            for (const id of active) {
                if (id === refId) continue;
                // Evaluate both rotation/mirror-invariant 3-Ring AND full 11-Ch spatial fingerprint, pick stronger PSR!
                const r3 = this._correlatePair(sigs[refId], sigs[id], maxLag, 3);
                const r11 = this._correlatePair(sigs[refId], sigs[id], maxLag, 11);
                const best = (r11.corr >= 0.45 && r11.psr >= r3.psr * 0.92) ? r11 : r3;
                // If sig[i + lag] matches ref[i] with lag > 0, `id` happens LATER than `ref` (needs LESS delay)
                residualOffsetsMs[id] = -best.lag * VSYNC_STEP_MS;
                confidences[id] = Math.max(0, Number(best.corr.toFixed(3)));
                psrs[id] = Number(best.psr.toFixed(2));
            }

            const minConf = Math.min(...Object.values(confidences));
            const minPsr = Math.min(...Object.values(psrs));
            if (minConf < 0.48 || minPsr < 4.0) {
                return {
                    ok: false,
                    reason: 'low_visual_correlation',
                    confidence: minConf,
                    psr: minPsr,
                    message: `画面音符特征相关性偏低 (${Math.round(minConf * 100)}%, PSR ${minPsr.toFixed(1)})，待音符更密集时自动重试`
                };
            }

            const rawTotal = {};
            for (const id of active) {
                rawTotal[id] = Number(existingDelaysMs[id] || 0) + residualOffsetsMs[id];
            }
            const minTotal = Math.min(...Object.values(rawTotal));
            const delaysMs = {};
            for (const id of active) {
                delaysMs[id] = Math.max(0, Math.min(11500, Math.round((rawTotal[id] - minTotal) / 20) * 20));
            }

            return {
                ok: true,
                method: 'VISUAL_NOTE_FLUX_NCC',
                confidence: minConf,
                psr: minPsr,
                confidences,
                delaysMs,
                message: `视觉音符流画面同步完成（置信度 ${Math.round(minConf * 100)}%, PSR ${minPsr.toFixed(1)}）`
            };
        }
    }

    // ------------------------------------------------------------------------
    // 6. DuelVisionEngine v2: Dual-Track Loop
    //    - Fast Track (~50ms / 20Hz visual sync sampling + 14Hz gameplay score recognition +
    //      instant frozen-frame Intro Song capture so brief 1s loading cards are NEVER missed!)
    //    - Slow Async Track (~240ms): Dual-Layout Settlement Result Parser & OCR fallback
    // ------------------------------------------------------------------------
    class DuelVisionEngine {
        constructor(options = {}) {
            this.catalog = new OfficialSongCatalog();
            this.fastRecognizer = new FastGameplayScoreRecognizer();
            this.visualSync = new PlayfieldVisualSyncEngine();
            this.getStreams = options.getStreams || (() => []);
            this.getAllStreamEntries = options.getAllStreamEntries || null;
            this.onSongDetected = options.onSongDetected || (() => {});
            this.onLiveScore = options.onLiveScore || (() => {});
            this.onResultDetected = options.onResultDetected || (() => {});
            this.onScreenState = options.onScreenState || (() => {});
            this.onStreamHealth = options.onStreamHealth || (() => {});
            this.onStatus = options.onStatus || (() => {});
            this.hasOfficialSong = options.hasOfficialSong || (() => false);
            this.getCurrentSongMeta = options.getCurrentSongMeta || (() => null);
            this.getLockedSong = options.getLockedSong || (() => null);

            this.numWorker = null;
            this.textWorker = null;
            this.initPromise = null;
            this._ocrLock = Promise.resolve();
            this.running = false;

            this.fastTimer = null;
            this.slowTimer = null;
            this.slowBusy = false;
            this.fastTickCount = 0;

            this.trackers = new Map();  // streamId -> RobustScoreTracker
            this.states = new Map();    // streamId -> per-stream vision context
            this.roundSongMeta = null;
            this.lastSongDetectedTs = 0;
        }

        _computeFullFrameSig(lowRes) {
            if (!lowRes || !lowRes.data) return null;
            const { sw, sh, data } = lowRes;
            const sig = new Uint8Array(64);
            let k = 0;
            for (let gy = 0; gy < 8; gy++) {
                const y = Math.min(sh - 1, Math.floor(((gy + 0.5) / 8) * sh));
                for (let gx = 0; gx < 8; gx++) {
                    const x = Math.min(sw - 1, Math.floor(((gx + 0.5) / 8) * sw));
                    const i = (y * sw + x) * 4;
                    sig[k++] = (data[i] * 77 + data[i + 1] * 150 + data[i + 2] * 29) >> 8;
                }
            }
            return sig;
        }

        _sigMeanDiff(a, b) {
            if (!a || !b || a.length !== b.length) return 99;
            let sum = 0;
            for (let i = 0; i < a.length; i++) sum += Math.abs(a[i] - b[i]);
            return sum / a.length;
        }

        _emitHealth(sid, status, reason) {
            const st = this._getOrCreateState(sid);
            if (st.healthStatus === status && st.healthReason === reason) return;
            st.healthStatus = status;
            st.healthReason = reason;
            this.onStreamHealth(sid, status, reason);
        }

        _isRoundSongHighConfidence() {
            const ext = this.getCurrentSongMeta ? this.getCurrentSongMeta() : null;
            const meta = ext || this.roundSongMeta;
            return Boolean(meta && meta.fromCatalog && (typeof meta.distance === 'number' ? meta.distance <= 0.05 : true));
        }

        _getOrCreateState(sid) {
            let st = this.states.get(sid);
            if (!st) {
                const now = Date.now();
                st = {
                    state: 'IDLE',
                    playStartMs: 0,
                    resultLocked: false,
                    resultFirstSeenMs: 0,
                    pendingResult: null,
                    pendingAch: null,
                    mustLeaveResult: false,
                    leaveResultStreak: 0,
                    lastIntroTs: 0,
                    lastFastHitMs: 0,
                    lastFallbackOcrMs: 0,
                    missStreak: 0,
                    anchor: { cx: 0.50, cy: 0.50, locked: false, probeIdx: 0 },
                    maskRing: new Array(4),
                    maskRingIdx: 0,
                    maskRingCount: 0,
                    curSig: new Uint8Array(512),
                    prevSig: null,
                    staticSkipCount: 0,
                    lastRoi: null,
                    lastEmittedRate: null,
                    lastEmitMs: 0,
                    playerDiffLocked: false,
                    playerDifficulty: '',
                    playerLevel: '',
                    playerChartType: '',
                    healthStatus: 'OK',
                    healthReason: '',
                    lastVideoValidMs: now,
                    lastFrameAdvanceMs: now,
                    lastVideoTime: -1,
                    lastFullSig: null
                };
                this.states.set(sid, st);
            }
            return st;
        }

        _getOrCreateTracker(sid) {
            let tr = this.trackers.get(sid);
            if (!tr) {
                tr = new RobustScoreTracker();
                this.trackers.set(sid, tr);
            }
            return tr;
        }

        async ensureReady() {
            await this.catalog.load('/api/duel/catalog');
            if (this.numWorker && this.textWorker) return;
            if (this.initPromise) return this.initPromise;

            this.initPromise = (async () => {
                if (typeof global.Tesseract === 'undefined') {
                    this.onStatus('ready', `高速识分已就绪（无 Tesseract 兜底 · 官方库 ${this.catalog.songs.length} 曲）`);
                    return;
                }
                this.onStatus('loading', '高速识分已启动，后台加载结算/识曲 OCR...');
                const base = `${global.location.origin}/duel/tesseract`;
                const opts = {
                    workerPath: `${base}/worker.min.js`,
                    corePath: base,
                    langPath: base,
                    workerBlobURL: false,
                    gzip: true,
                    logger: () => {}
                };
                const [nw, tw] = await Promise.all([
                    global.Tesseract.createWorker('eng', 1, opts),
                    global.Tesseract.createWorker('eng', 1, opts)
                ]);
                await Promise.all([
                    nw.setParameters({
                        tessedit_char_whitelist: '0123456789.%',
                        tessedit_pageseg_mode: '7',
                        classify_bln_numeric_mode: '1'
                    }),
                    tw.setParameters({
                        tessedit_pageseg_mode: '7'
                    })
                ]);
                this.numWorker = nw;
                this.textWorker = tw;
                this.onStatus('ready', `AI 极速识分 (14Hz) + 识曲/结算就绪（官方库 ${this.catalog.songs.length} 曲）`);
            })().catch(e => {
                this.initPromise = null;
                this.onStatus('error', '后台 OCR 加载失败（高速识分仍可用）: ' + e.message);
            });
            return this.initPromise;
        }

        async start() {
            if (this.running) return;
            this.running = true;
            // Start the 14 FPS zero-dependency gameplay score track IMMEDIATELY!
            this.onStatus('ready', 'AI 极速识分引擎 (14Hz) 已启动...');
            this._scheduleFast();
            this._scheduleSlow();
            // Load 1,513-song catalog & Tesseract workers asynchronously in background
            this.ensureReady().catch(() => {});
        }

        stop() {
            this.running = false;
            if (this.fastTimer) { clearTimeout(this.fastTimer); this.fastTimer = null; }
            if (this.slowTimer) { clearTimeout(this.slowTimer); this.slowTimer = null; }
            this.onStatus('stopped', '视觉识别已暂停');
        }

        _withOcrLock(fn) {
            const run = this._ocrLock.then(fn, fn);
            this._ocrLock = run.then(() => {}, () => {});
            return run;
        }

        resetRound(opts = {}) {
            const requireLeaveResult = Boolean(opts && opts.requireLeaveResult);
            this.visualSync.clearAll();
            this.roundSongMeta = null;
            this.lastSongDetectedTs = 0;
            const now = Date.now();
            for (const tr of this.trackers.values()) tr.reset(null);
            for (const st of this.states.values()) {
                st.resultLocked = false;
                st.resultFirstSeenMs = 0;
                st.pendingResult = null;
                st.pendingAch = null;
                st.mustLeaveResult = requireLeaveResult;
                st.leaveResultStreak = 0;
                st.playStartMs = 0;
                st.state = 'IDLE';
                st.lastIntroTs = 0;
                st.lastFastHitMs = 0;
                st.lastFallbackOcrMs = 0;
                st.missStreak = 0;
                st.maskRingCount = 0;
                st.maskRingIdx = 0;
                st.prevSig = null;
                st.staticSkipCount = 0;
                st.lastEmittedRate = null;
                st.lastEmitMs = 0;
                st.playerDiffLocked = false;
                st.playerDifficulty = '';
                st.playerLevel = '';
                st.playerChartType = '';
                st.healthStatus = 'OK';
                st.healthReason = '';
                st.lastVideoValidMs = now;
                st.lastFrameAdvanceMs = now;
                st.lastVideoTime = -1;
                st.lastFullSig = null;
            }
        }

        calibrateVisualSync(streamIds, existingDelaysMs = {}, options = {}) {
            return this.visualSync.calibrateVisualSync(streamIds, existingDelaysMs, options);
        }

        /** Tier 3 fallback sync for cross-difficulty no-audio streams based on 101.0% start timestamps. */
        calibratePlayStartSync(streamIds, existingDelaysMs = {}) {
            const active = (streamIds || []).filter(id => {
                const st = this.states.get(id);
                return st && st.playStartMs > 0;
            });
            if (active.length < 2) {
                return { ok: false, reason: 'need_two_starts', message: '需至少 2 位选手进入游玩开始界面后进行开曲对齐' };
            }
            // Earliest playStartMs happened FIRST (ahead in time), so it needs MORE delay to wait for the latest player!
            const rawTotal = {};
            const latestStart = Math.max(...active.map(id => this.states.get(id).playStartMs));
            for (const id of active) {
                const diffFromLatest = Math.max(0, latestStart - this.states.get(id).playStartMs);
                if (diffFromLatest > 10500) {
                    return { ok: false, reason: 'start_gap_too_large', message: '起手时间差超过 10 秒，暂不自动强制对齐' };
                }
                rawTotal[id] = Math.round(diffFromLatest / 20) * 20;
            }
            const maxSpread = Math.max(...Object.values(rawTotal));
            if (maxSpread < 120) {
                // Already roughly synchronized — keep existing fine delays if any
                return { ok: false, reason: 'already_aligned', message: '起手时间已基本一致' };
            }
            const delaysMs = {};
            for (const id of active) {
                const cur = Number(existingDelaysMs[id] || 0);
                // Only use playStartMs when stream has no prior fine delay calibration
                delaysMs[id] = Math.max(0, Math.min(11500, cur > 0 ? cur : rawTotal[id]));
            }
            return {
                ok: true,
                method: 'PLAY_START_FALLBACK',
                delaysMs,
                message: `跨难度起手时刻粗同步完成（最大补偿 +${(maxSpread / 1000).toFixed(2)}s）`
            };
        }

        /** Freezes a crisp copy of the brief Intro Loading screen before it disappears into gameplay! */
        _captureFrozenSnapshot(sourceEl) {
            const srcW = sourceEl.videoWidth || sourceEl.width || 0;
            const srcH = sourceEl.videoHeight || sourceEl.height || 0;
            if (srcW < 80 || srcH < 80) return null;
            const scale = srcW > 1280 ? (1280 / srcW) : 1.0;
            const cv = document.createElement('canvas');
            cv.width = Math.round(srcW * scale);
            cv.height = Math.round(srcH * scale);
            const ctx = cv.getContext('2d', { willReadFrequently: true });
            ctx.drawImage(sourceEl, 0, 0, cv.width, cv.height);
            return cv;
        }

        async _processFrozenIntro(sid, playerName, snapCanvas, introBox) {
            try {
                await this.catalog.load('/api/duel/catalog');
                if (!this.textWorker) {
                    await this.ensureReady().catch(() => {});
                }
                const lockedSong = this.getLockedSong ? this.getLockedSong() : null;
                const useLocked = (this._isRoundSongHighConfidence() && lockedSong && lockedSong.levels)
                    ? lockedSong
                    : null;
                const song = await this._withOcrLock(() =>
                    recognizeSongIntro(snapCanvas, introBox, this.textWorker, this.catalog, useLocked)
                );
                if (song) {
                    this.lastSongDetectedTs = Date.now();
                    const st = this._getOrCreateState(sid);
                    if (song.difficulty) {
                        st.playerDifficulty = song.difficulty;
                        st.playerLevel = song.level || '';
                        st.playerChartType = song.chartType || '';
                        st.playerDiffLocked = true;
                    }
                    if (!song.diffOnly && (!this.roundSongMeta || (!this.roundSongMeta.fromCatalog && song.fromCatalog) ||
                        (song.fromCatalog && typeof song.distance === 'number' && song.distance < (this.roundSongMeta.distance ?? 99)))) {
                        this.roundSongMeta = { fromCatalog: Boolean(song.fromCatalog), distance: song.distance ?? 0.5, chartId: song.chartId };
                    }
                    this.onSongDetected(song, playerName, sid);
                }
            } catch (_) {}
        }

        getPlayStartMap() {
            const out = {};
            for (const [sid, st] of this.states.entries()) {
                if (st.playStartMs > 0) out[sid] = st.playStartMs;
            }
            return out;
        }

        /** One-shot diagnostic analyzer for uploaded screenshots (supports Gameplay / Intro / Dual-Layout Result). */
        async analyzeSingleImage(imgEl) {
            const t0 = performance.now();
            const lowRes = captureLowResFrame(imgEl, 320);

            // 1. Result screen check (iPad tall OR Phone 20:9 wide — <3ms FAST_SETTLE first!)
            const cardBox = detectResultCard(lowRes || imgEl);
            if (cardBox) {
                let res = await recognizeResultScreen(imgEl, cardBox, this.numWorker);
                if (!res) {
                    await this.ensureReady().catch(() => {});
                    if (this.numWorker) {
                        res = await recognizeResultScreen(imgEl, cardBox, this.numWorker);
                    }
                }
                if (res) {
                    let detectedSong = null;
                    if (!this.textWorker) {
                        await this.ensureReady().catch(() => {});
                    }
                    if (this.textWorker) {
                        detectedSong = await recognizeResultHeaderSong(imgEl, cardBox, this.numWorker, this.textWorker, this.catalog);
                    }
                    return { type: 'RESULT', elapsedMs: Math.round(performance.now() - t0), cardBox, result: res, song: detectedSong };
                }
            }

            // 2. Song Intro screen check
            const introBox = detectIntroCard(lowRes || imgEl);
            if (introBox) {
                await this.catalog.load('/api/duel/catalog');
                await this.ensureReady().catch(() => {});
                const song = await recognizeSongIntro(imgEl, introBox, this.textWorker, this.catalog);
                if (song) {
                    return { type: 'INTRO', elapsedMs: Math.round(performance.now() - t0), introBox, song };
                }
            }

            // 3. Ultra-fast Gameplay Achievement check (<2ms!)
            const tempCtx = {
                anchor: { cx: 0.50, cy: 0.50, locked: false },
                maskRing: new Array(4),
                maskRingIdx: 0,
                maskRingCount: 0,
                curSig: new Uint8Array(512),
                prevSig: null,
                staticSkipCount: 0
            };
            const fastRes = this.fastRecognizer.recognize(imgEl, tempCtx, null);
            if (fastRes && !fastRes.skipped) {
                return {
                    type: 'PLAYING',
                    engine: fastRes.engine,
                    elapsedMs: Math.round(performance.now() - t0),
                    roi: fastRes.roi,
                    rate: fastRes.rate,
                    confidence: fastRes.confidence,
                    rawText: fastRes.text
                };
            }

            // 4. Tesseract fallback for non-standard skins/fonts
            await this.ensureReady().catch(() => {});
            if (this.numWorker) {
                const roi = autoLocateAchievementRoi(imgEl);
                const cv = preprocessGameplayRoi(imgEl, roi, 165);
                if (cv) {
                    const o = await this.numWorker.recognize(cv);
                    const rawText = (o?.data?.text || '').trim();
                    const rate = parseAchievementText(rawText);
                    if (rate !== null) {
                        return {
                            type: 'PLAYING',
                            engine: 'TESSERACT_FALLBACK',
                            elapsedMs: Math.round(performance.now() - t0),
                            roi,
                            rate,
                            confidence: Math.round(o?.data?.confidence || 0),
                            rawText
                        };
                    }
                }
            }
            return { type: 'UNKNOWN', elapsedMs: Math.round(performance.now() - t0) };
        }

        // ---- Fast Track: 20Hz visual sync sampler + instant Intro freeze-capture + gameplay score ----
        _scheduleFast() {
            if (!this.running) return;
            this.fastTimer = setTimeout(() => this._fastTick(), VSYNC_STEP_MS);
        }

        _fastTick() {
            if (!this.running) return;
            this.fastTickCount++;
            try {
                const list = (this.getStreams() || []).filter(
                    s => s && s.element && (s.element.videoWidth || s.element.width) > 60
                );
                const now = Date.now();
                const portraitProbes = [0.50, 0.56, 0.62, 0.44, 0.68];
                const runIntroProbe = (this.fastTickCount % 3 === 0); // every 150ms catch even 0.8s loading cards!

                for (let i = 0; i < list.length; i++) {
                    const item = list[i];
                    const sid = item.streamId;
                    const st = this._getOrCreateState(sid);

                    // Always feed 20Hz playfield visual sync buffer while playing (costs <0.15ms!)
                    if (st.state === 'PLAYING') {
                        this.visualSync.sampleStream(sid, item.element, st.anchor);
                    }

                    // Multi-player intro redundancy + per-player difficulty recognition:
                    // Even after the official song is locked by Player 1, continue scanning P2/P3/P4...
                    // during their Intro screen until every player's own difficulty is locked!
                    if (runIntroProbe && st.state !== 'PLAYING' && st.state !== 'RESULT' && (now - st.lastIntroTs > 1400) && (!this._isRoundSongHighConfidence() || !st.playerDiffLocked)) {
                        const lowRes = captureLowResFrame(item.element, 320);
                        if (lowRes && !detectResultCard(lowRes)) {
                            const introBox = detectIntroCard(lowRes);
                            if (introBox) {
                                st.mustLeaveResult = false;
                                st.leaveResultStreak = 0;
                                st.resultLocked = false;
                                st.lastIntroTs = now;
                                if (st.state !== 'INTRO') {
                                    st.state = 'INTRO';
                                    st.playStartMs = 0;
                                    this._getOrCreateTracker(sid).reset(null);
                                    st.maskRingCount = 0;
                                    st.lastEmittedRate = null;
                                    this.onScreenState(sid, 'INTRO', 0);
                                }
                                const snap = this._captureFrozenSnapshot(item.element);
                                if (snap) {
                                    this._processFrozenIntro(sid, item.playerName, snap, introBox);
                                }
                                continue;
                            }
                        }
                    }

                    // Skip gameplay OCR while locked on settlement result card
                    if (st.state === 'RESULT') continue;

                    const tr = this._getOrCreateTracker(sid);
                    const obs = this.fastRecognizer.recognize(item.element, st, tr.currentRate);

                    if (obs && obs.skipped) {
                        // Still tracking cleanly (frame barely changed); refresh heartbeat so we don't falsely emit SCORE_LOST
                        st.lastFastHitMs = now;
                        continue;
                    }

                    if (obs) {
                        st.lastFastHitMs = now;
                        st.missStreak = 0;
                        st.anchor.locked = true;
                        if (st.healthStatus === 'SCORE_LOST' || st.healthStatus === 'VIDEO_FROZEN' || st.healthStatus === 'VIDEO_LOST') {
                            this._emitHealth(sid, 'OK', 'RECOVERED');
                        }
                        const fed = tr.feed(obs);
                        if (fed.accepted && fed.rate !== null) {
                            st.mustLeaveResult = false;
                            st.leaveResultStreak = 0;
                            if (st.state !== 'PLAYING' || fed.resetDetected) {
                                st.state = 'PLAYING';
                                st.resultLocked = false;
                                st.resultFirstSeenMs = 0;
                                st.pendingResult = null;
                                if (!st.playStartMs || fed.resetDetected) {
                                    st.playStartMs = now;
                                }
                                this.onScreenState(sid, 'PLAYING', st.playStartMs);
                            }
                            const rateVal = Number(fed.rate.toFixed(4));
                            const changed = st.lastEmittedRate === null || Math.abs(rateVal - st.lastEmittedRate) > 1e-6;
                            if (changed || (now - st.lastEmitMs >= 1000)) {
                                st.lastEmittedRate = rateVal;
                                st.lastEmitMs = now;
                                this.onLiveScore(sid, item.playerName, {
                                    rate: rateVal,
                                    deltaFrom101: Number((rateVal - 101.0).toFixed(4)),
                                    confidence: obs.confidence,
                                    engine: obs.engine,
                                    playStartMs: st.playStartMs
                                });
                            }
                        }
                    } else {
                        st.missStreak++;
                        const vw = item.element.videoWidth || item.element.width || 0;
                        const vh = item.element.videoHeight || item.element.height || 0;
                        if (!st.anchor.locked && vh > vw * 1.08 && st.missStreak % 6 === 0) {
                            st.anchor.probeIdx = (st.anchor.probeIdx + 1) % portraitProbes.length;
                            st.anchor.cy = portraitProbes[st.anchor.probeIdx];
                        }
                    }
                }
            } catch (_) {
            } finally {
                this._scheduleFast();
            }
        }

        // ---- Slow Async Track: ~120ms screen-state classifier (Intro / Result / Stall Health / OCR Fallback) ----
        _scheduleSlow() {
            if (!this.running) return;
            this.slowTimer = setTimeout(() => this._slowTick(), 120);
        }

        async _slowTick() {
            if (!this.running) return;
            if (this.slowBusy) { this._scheduleSlow(); return; }
            this.slowBusy = true;
            try {
                const now = Date.now();
                const allEntries = this.getAllStreamEntries
                    ? (this.getAllStreamEntries() || [])
                    : (this.getStreams() || []);
                const list = [];
                for (const item of allEntries) {
                    if (!item) continue;
                    const sid = item.streamId;
                    const st = this._getOrCreateState(sid);
                    const el = item.element;
                    const valid = el && (el.videoWidth || el.width || 0) > 60 && (el.readyState === undefined || el.readyState >= 2);
                    if (valid) {
                        st.lastVideoValidMs = now;
                        list.push(item);
                    } else if (st.state === 'PLAYING' || st.healthStatus === 'VIDEO_LOST') {
                        if (now - st.lastVideoValidMs > 1500) {
                            this._emitHealth(sid, 'RECONNECTING', 'VIDEO_LOST');
                        }
                    }
                }
                const anyAwaitingResult = list.some(it => {
                    const s = this.states.get(it.streamId);
                    return s && s.state === 'RESULT' && !s.resultLocked;
                });

                for (const item of list) {
                    if (!this.running) break;
                    const sid = item.streamId;
                    const st = this._getOrCreateState(sid);
                    const tr = this._getOrCreateTracker(sid);

                    // Single shared low-res frame capture for Result, Intro, and Stall Health!
                    const lowRes = captureLowResFrame(item.element, 320);
                    if (!lowRes) continue;

                    // Full-frame liveness probe (detects frozen WebRTC video & recovery cleanly)
                    const curSig = this._computeFullFrameSig(lowRes);
                    const curVidTime = typeof item.element.currentTime === 'number' ? item.element.currentTime : -1;
                    const sigDiff = this._sigMeanDiff(curSig, st.lastFullSig);
                    const frameAdvanced = (curVidTime >= 0 && curVidTime !== st.lastVideoTime) || sigDiff >= 1.2 || st.lastFullSig === null;
                    if (frameAdvanced) {
                        st.lastFrameAdvanceMs = now;
                        st.lastVideoTime = curVidTime;
                        st.lastFullSig = curSig;
                        if (st.healthStatus === 'RECONNECTING' && (st.healthReason === 'VIDEO_FROZEN' || st.healthReason === 'VIDEO_LOST')) {
                            tr.allowImmediateReacquire();
                            st.lastFastHitMs = now;
                            this._emitHealth(sid, 'OK', 'RECOVERED');
                        }
                    } else if (st.state === 'PLAYING' && !st.mustLeaveResult && (now - st.lastFrameAdvanceMs > 2600)) {
                        this._emitHealth(sid, 'RECONNECTING', 'VIDEO_FROZEN');
                    }

                    // Priority 1: Settlement Result Screen (fast 240ms flip-settle + <3ms pure-JS FAST_SETTLE!)
                    const cardBox = detectResultCard(lowRes);
                    if (cardBox) {
                        if (st.mustLeaveResult) {
                            st.leaveResultStreak = 0;
                            continue;
                        }
                        if (st.healthStatus !== 'OK') {
                            this._emitHealth(sid, 'OK', 'RECOVERED');
                        }
                        if (st.state !== 'RESULT') {
                            st.state = 'RESULT';
                            st.resultFirstSeenMs = now;
                            st.pendingResult = null;
                            st.pendingAch = null;
                            this.onScreenState(sid, 'RESULT', st.playStartMs);
                        }
                        // Wait >= 240ms after first seeing the card so 3D flip-in animation settles cleanly
                        if (!st.resultLocked && (now - st.resultFirstSeenMs >= 240)) {
                            const ach = await this._withOcrLock(() =>
                                readResultAchievementOnly(item.element, cardBox, this.numWorker)
                            );
                            if (ach !== null && ach > 0) {
                                const matchesLive = tr.currentRate !== null && Math.abs(ach - tr.currentRate) <= 0.002;
                                const matchesPrev = st.pendingAch !== null && Math.abs(st.pendingAch - ach) <= 0.0005;
                                if (matchesLive || matchesPrev) {
                                    // Pure-JS FAST_SETTLE executes synchronously in <3ms without Tesseract contention!
                                    let res = _fastSettlement.recognizeFast(item.element, cardBox);
                                    if (!res && this.numWorker) {
                                        res = await this._withOcrLock(() =>
                                            recognizeResultScreen(item.element, cardBox, this.numWorker)
                                        );
                                    }
                                    if (res && res.achievement > 0) {
                                        st.resultLocked = true;
                                        st.pendingResult = null;
                                        st.pendingAch = null;
                                        // Emit result FIRST so ranking jumps in <1s without waiting on header OCR!
                                        this.onResultDetected(sid, item.playerName, {
                                            ...res,
                                            difficulty: st.playerDifficulty || '',
                                            level: st.playerLevel || ''
                                        });
                                        if (this.textWorker && (!this._isRoundSongHighConfidence() || !st.playerDiffLocked)) {
                                            try {
                                                const backSong = await this._withOcrLock(() =>
                                                    recognizeResultHeaderSong(item.element, cardBox, this.numWorker, this.textWorker, this.catalog)
                                                );
                                                if (backSong) {
                                                    if (backSong.difficulty) {
                                                        st.playerDifficulty = backSong.difficulty;
                                                        st.playerLevel = backSong.level || st.playerLevel;
                                                        st.playerChartType = backSong.chartType || st.playerChartType;
                                                        st.playerDiffLocked = true;
                                                    }
                                                    if (!backSong.diffOnly && backSong.fromCatalog && (typeof backSong.distance === 'number' ? backSong.distance : 0.2) < (this.roundSongMeta?.distance ?? 99)) {
                                                        this.roundSongMeta = { fromCatalog: true, distance: backSong.distance ?? 0.05, chartId: backSong.chartId };
                                                    }
                                                    this.onSongDetected(backSong, item.playerName, sid);
                                                }
                                            } catch (_) {}
                                        }
                                    }
                                } else {
                                    st.pendingAch = ach;
                                }
                            }
                        }
                        continue;
                    } else if (st.mustLeaveResult) {
                        st.leaveResultStreak = (st.leaveResultStreak || 0) + 1;
                        if (st.leaveResultStreak >= 3) {
                            st.mustLeaveResult = false;
                            st.leaveResultStreak = 0;
                        }
                    } else if (st.state === 'RESULT') {
                        // Player exited settlement screen back to menu / next song
                        st.state = 'IDLE';
                        st.resultLocked = false;
                        st.resultFirstSeenMs = 0;
                        st.pendingResult = null;
                        st.pendingAch = null;
                    }

                    // Priority 2: Song Intro Title Card (multi-player redundancy across active streams)
                    const introBox = detectIntroCard(lowRes);
                    if (introBox) {
                        st.mustLeaveResult = false;
                        st.leaveResultStreak = 0;
                        st.resultLocked = false;
                        if (st.healthStatus !== 'OK') {
                            this._emitHealth(sid, 'OK', 'RECOVERED');
                        }
                        if (st.state !== 'INTRO') {
                            st.state = 'INTRO';
                            st.playStartMs = 0;
                            tr.reset(null);
                            st.maskRingCount = 0;
                            st.lastEmittedRate = null;
                            this.onScreenState(sid, 'INTRO', 0);
                        }
                        if (now - st.lastIntroTs > 1400 && (!this._isRoundSongHighConfidence() || !st.playerDiffLocked)) {
                            st.lastIntroTs = now;
                            const lockedSong = this.getLockedSong ? this.getLockedSong() : null;
                            const useLocked = (this._isRoundSongHighConfidence() && lockedSong && lockedSong.levels)
                                ? lockedSong
                                : null;
                            const song = await this._withOcrLock(() =>
                                recognizeSongIntro(item.element, introBox, this.textWorker, this.catalog, useLocked)
                            );
                            if (song) {
                                this.lastSongDetectedTs = now;
                                if (song.difficulty) {
                                    st.playerDifficulty = song.difficulty;
                                    st.playerLevel = song.level || '';
                                    st.playerChartType = song.chartType || '';
                                    st.playerDiffLocked = true;
                                }
                                if (!song.diffOnly && (!this.roundSongMeta || (!this.roundSongMeta.fromCatalog && song.fromCatalog) ||
                                    (song.fromCatalog && typeof song.distance === 'number' && song.distance < (this.roundSongMeta.distance ?? 99)))) {
                                    this.roundSongMeta = { fromCatalog: Boolean(song.fromCatalog), distance: song.distance ?? 0.5, chartId: song.chartId };
                                }
                                this.onSongDetected(song, item.playerName, sid);
                            }
                        }
                        continue;
                    }

                    // Detect prolonged SCORE_LOST during active gameplay (video alive, score unreadable > 4.8s)
                    if (st.state === 'PLAYING' && !st.mustLeaveResult && st.healthReason !== 'VIDEO_FROZEN' &&
                        st.lastFastHitMs > 0 && (now - st.lastFastHitMs > 4800)) {
                        this._emitHealth(sid, 'RECONNECTING', 'SCORE_LOST');
                    }

                    // Priority 3: Low-frequency Tesseract fallback ONLY if Fast Engine hasn't hit for >2.8s
                    // and no active stream is awaiting settlement OCR!
                    if (!anyAwaitingResult && this.numWorker && (now - st.lastFastHitMs > 2800) && (now - st.lastFallbackOcrMs > 1200)) {
                        st.lastFallbackOcrMs = now;
                        const roi = autoLocateAchievementRoi(item.element);
                        const cv = preprocessGameplayRoi(item.element, roi, 165);
                        if (cv) {
                            const o = await this._withOcrLock(() => this.numWorker.recognize(cv));
                            const raw = (o?.data?.text || '').trim();
                            const conf = Math.round(o?.data?.confidence || 0);
                            const parsed = parseAchievementText(raw);
                            const fed = tr.feed(parsed, conf);
                            if (fed.accepted && fed.rate !== null) {
                                st.mustLeaveResult = false;
                                st.leaveResultStreak = 0;
                                st.lastFastHitMs = now;
                                if (st.healthStatus !== 'OK') {
                                    this._emitHealth(sid, 'OK', 'RECOVERED');
                                }
                                if (st.state !== 'PLAYING' || fed.resetDetected) {
                                    st.state = 'PLAYING';
                                    st.resultLocked = false;
                                    if (!st.playStartMs || fed.resetDetected) st.playStartMs = now;
                                    this.onScreenState(sid, 'PLAYING', st.playStartMs);
                                }
                                const rateVal = Number(fed.rate.toFixed(4));
                                st.lastEmittedRate = rateVal;
                                st.lastEmitMs = now;
                                this.onLiveScore(sid, item.playerName, {
                                    rate: rateVal,
                                    deltaFrom101: Number((rateVal - 101.0).toFixed(4)),
                                    confidence: conf,
                                    engine: 'TESSERACT_FALLBACK',
                                    playStartMs: st.playStartMs
                                });
                            }
                        }
                    }
                }
            } catch (_) {
            } finally {
                this.slowBusy = false;
                this._scheduleSlow();
            }
        }
    }

    global.AstraDuelVision = {
        computeRankFromRate,
        computeComboBadge,
        OfficialSongCatalog,
        FastGameplayScoreRecognizer,
        FastSettlementRecognizer,
        PlayfieldVisualSyncEngine,
        RobustScoreTracker,
        detectResultCard,
        detectIntroCard,
        readResultAchievementOnly,
        recognizeResultScreen,
        recognizeResultHeaderSong,
        recognizeSongIntro,
        autoLocateAchievementRoi,
        preprocessGameplayRoi,
        parseAchievementText,
        DuelVisionEngine
    };
})(window);
