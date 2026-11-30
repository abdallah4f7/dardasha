// Changes this browser's voice in a call before it is sent: bigger (lower),
// smaller (higher), alien, robot, or with an echo. The web twin of VoiceFx.kt.
//
// The microphone goes through an audio worklet into a new track. A call only
// goes through it once someone picks a voice. Nothing leaves the browser.
window.dardashaVoice = (() => {
  const PROCESSOR = `
    const SIZE = 1 << 16;
    const MASK = SIZE - 1;
    const GRAIN = 0.04; // pitch is moved by reading back through the last this-many seconds

    class Voice extends AudioWorkletProcessor {
      constructor() {
        super();
        this.voice = 'normal';
        this.heard = new Float32Array(SIZE); // the voice as it came in
        this.sent = new Float32Array(SIZE); // the voice as it went out, for echoes
        this.at = 0;
        this.phase = 0;
        this.clock = 0; // seconds, wrapping each second, for the wobbles
        this.port.onmessage = (e) => {
          this.voice = e.data;
          this.heard.fill(0);
          this.sent.fill(0);
          this.phase = 0;
        };
      }

      // Two read heads slide through what was just heard at ratio times the speed
      // it came in; each fades out as it jumps back, while the other is loudest.
      shift(ratio) {
        const grain = GRAIN * sampleRate;
        this.phase = (((this.phase + (1 - ratio) / grain) % 1) + 1) % 1;
        let y = 0;
        for (let k = 0; k < 2; k++) {
          const p = (this.phase + k * 0.5) % 1;
          const pos = this.at - 1 - p * grain;
          const i = Math.floor(pos);
          const f = pos - i;
          const s = this.heard[i & MASK] * (1 - f) + this.heard[(i + 1) & MASK] * f;
          const g = Math.sin(Math.PI * p);
          y += s * g * g;
        }
        return y;
      }

      shape(x) {
        const at = this.at;
        this.heard[at] = x;
        this.clock = (this.clock + 1 / sampleRate) % 1;
        let y;
        switch (this.voice) {
          case 'deep': y = this.shift(0.7); break;
          case 'high': y = this.shift(1.7); break;
          case 'alien':
            y = this.shift(1.35 + 0.12 * Math.sin(2 * Math.PI * 5 * this.clock)) +
              0.35 * this.sent[(at - Math.floor(0.09 * sampleRate)) & MASK];
            break;
          case 'robot': y = x * 1.6 * Math.sin(2 * Math.PI * 60 * this.clock); break;
          case 'echo': y = x + 0.5 * this.sent[(at - Math.floor(0.25 * sampleRate)) & MASK]; break;
          default: y = x;
        }
        y = Math.max(-1, Math.min(1, y));
        this.sent[at] = y;
        this.at = (at + 1) & MASK;
        return y;
      }

      process(inputs, outputs) {
        const input = inputs[0]?.[0];
        const out = outputs[0];
        if (!input) return true;
        for (let i = 0; i < input.length; i++) {
          const y = this.voice === 'normal' ? input[i] : this.shape(input[i]);
          for (const ch of out) ch[i] = y;
        }
        return true;
      }
    }
    registerProcessor('dardasha-voice', Voice);
  `;

  let voice = 'normal';
  let run = null;

  return {
    available: typeof AudioWorkletNode === 'function',

    set(v) {
      voice = v;
      run?.node?.port.postMessage(v);
    },

    /// The changed voice of [mic], as a new stream. Until the worklet loads, the
    /// voice passes through as it is.
    start(mic) {
      this.stop();
      const ctx = new AudioContext();
      ctx.resume().catch(() => {});
      const source = ctx.createMediaStreamSource(mic);
      const out = ctx.createMediaStreamDestination();
      source.connect(out);
      const r = { ctx, source, out, node: null };
      run = r;
      const url = URL.createObjectURL(new Blob([PROCESSOR], { type: 'text/javascript' }));
      ctx.audioWorklet
        .addModule(url)
        .then(() => {
          if (run !== r) return;
          r.node = new AudioWorkletNode(ctx, 'dardasha-voice', { outputChannelCount: [1] });
          r.node.port.postMessage(voice);
          source.disconnect();
          source.connect(r.node).connect(out);
        })
        .catch((e) => console.error('voice fx', e))
        .finally(() => URL.revokeObjectURL(url));
      return out.stream;
    },

    stop() {
      if (!run) return;
      for (const t of run.out.stream.getTracks()) t.stop();
      run.ctx.close().catch(() => {});
      run = null;
    },
  };
})();
