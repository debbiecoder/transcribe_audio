const MIC_ICON = `
  <svg viewBox="0 0 24 24" aria-hidden="true">
    <rect x="9" y="3" width="6" height="11" rx="3" fill="currentColor"/>
    <path d="M5.5 11a6.5 6.5 0 0 0 13 0M12 17.5V21M8.5 21h7" fill="none" stroke="currentColor" stroke-width="1.7" stroke-linecap="round"/>
  </svg>`;
const STOP_ICON = `
  <svg viewBox="0 0 24 24" aria-hidden="true">
    <rect x="6" y="6" width="12" height="12" rx="2" fill="currentColor"/>
  </svg>`;

const els = {
  lyricsPanel: document.getElementById("lyricsPanel"),
  languageTabs: document.getElementById("languageTabs"),
  transcriptView: document.getElementById("transcriptView"),
  autoMode: document.getElementById("autoMode"),
  songHeadline: document.getElementById("songHeadline"),
  candidates: document.getElementById("candidates"),
  nextPart: document.getElementById("nextPart"),
  errorBar: document.getElementById("errorBar"),
  errorText: document.getElementById("errorText"),
  recordButton: document.getElementById("recordButton"),
  recordIcon: document.getElementById("recordIcon"),
  recordLabel: document.getElementById("recordLabel"),
  statusWrap: document.getElementById("statusWrap"),
  statusText: document.getElementById("statusText"),
  serverAddress: document.getElementById("serverAddress"),
  importButton: document.getElementById("importButton"),
  fileInput: document.getElementById("fileInput"),
  copyButton: document.getElementById("copyButton"),
  clearButton: document.getElementById("clearButton"),
  disconnected: document.getElementById("disconnected"),
};

const last = {
  lyricsKey: null,
  songIndex: null,
  sectionIndex: null,
  candidatesKey: null,
  tabsKey: null,
};

let state = null;
let localError = null;
let socket = null;
let reconnectTimer = null;

const audio = {
  context: null,
  stream: null,
  source: null,
  processor: null,
};

function send(message) {
  if (socket && socket.readyState === WebSocket.OPEN) {
    socket.send(JSON.stringify(message));
  }
}

function connect() {
  clearTimeout(reconnectTimer);
  const scheme = location.protocol === "https:" ? "wss:" : "ws:";
  socket = new WebSocket(`${scheme}//${location.host}/ws`);
  socket.binaryType = "arraybuffer";

  socket.onopen = () => {
    els.disconnected.classList.add("hidden");
  };
  socket.onmessage = (event) => {
    if (typeof event.data !== "string") return;
    try {
      state = JSON.parse(event.data);
      render();
    } catch (error) {
      console.error("Bad state message", error);
    }
  };
  socket.onclose = () => {
    stopAudio();
    els.disconnected.classList.remove("hidden");
    reconnectTimer = setTimeout(connect, 1000);
  };
  socket.onerror = () => {
    socket?.close();
  };
}

// MARK: - Microphone capture

function resampleTo16k(input, sampleRate) {
  const target = 16000;
  if (sampleRate === target) return input;
  const ratio = sampleRate / target;
  const length = Math.max(1, Math.floor(input.length / ratio));
  const output = new Float32Array(length);
  for (let i = 0; i < length; i++) {
    const start = Math.floor(i * ratio);
    const end = Math.min(input.length, Math.max(start + 1, Math.floor((i + 1) * ratio)));
    let sum = 0;
    for (let j = start; j < end; j++) sum += input[j];
    output[i] = sum / (end - start);
  }
  return output;
}

function encodeInt16(samples) {
  const pcm = new Int16Array(samples.length);
  for (let i = 0; i < samples.length; i++) {
    const value = Math.max(-1, Math.min(1, samples[i]));
    pcm[i] = value < 0 ? Math.round(value * 0x8000) : Math.round(value * 0x7fff);
  }
  return pcm;
}

async function startAudio() {
  if (audio.context) return;
  if (!navigator.mediaDevices?.getUserMedia) {
    throw new Error("Microphone access isn't available in this browser.");
  }
  const stream = await navigator.mediaDevices.getUserMedia({
    audio: {
      echoCancellation: false,
      noiseSuppression: false,
      autoGainControl: false,
      channelCount: 1,
    },
    video: false,
  });
  const AudioContextClass = window.AudioContext || window.webkitAudioContext;
  const context = new AudioContextClass();
  const source = context.createMediaStreamSource(stream);
  const createProcessor = context.createScriptProcessor || context.webkitScriptProcessor;
  const processor = createProcessor.call(context, 4096, 1, 1);
  processor.onaudioprocess = (event) => {
    event.outputBuffer.getChannelData(0).fill(0);
    if (!socket || socket.readyState !== WebSocket.OPEN) return;
    const input = event.inputBuffer.getChannelData(0);
    const pcm = encodeInt16(resampleTo16k(input, context.sampleRate));
    socket.send(pcm.buffer);
  };
  source.connect(processor);
  processor.connect(context.destination);
  if (context.state === "suspended") await context.resume();
  Object.assign(audio, { context, stream, source, processor });
}

function stopAudio() {
  if (!audio.context) return;
  try {
    audio.processor?.disconnect();
    audio.source?.disconnect();
  } catch (_) {}
  audio.stream?.getTracks().forEach((track) => track.stop());
  const context = audio.context;
  audio.context = null;
  audio.stream = null;
  audio.source = null;
  audio.processor = null;
  context.close().catch(() => {});
}

// MARK: - Rendering

function el(tag, className, text) {
  const node = document.createElement(tag);
  if (className) node.className = className;
  if (text !== undefined) node.textContent = text;
  return node;
}

function emptyLyricsHint(s) {
  if (s.songCount === 0) return "Import a songbook to see lyrics here.";
  if (s.isAutoMode) return "Lyrics will appear here once the song and part are recognized.";
  return "Auto-mode is off. Click a song guess on the right to see its full lyrics.";
}

function renderLyrics(s) {
  const key = s.currentSong
    ? `${s.currentSongIndex}|${s.currentSectionIndex}|${s.isAutoMode}|${s.currentSong.title}|${s.currentSong.sections.length}`
    : `empty|${s.songCount}|${s.isAutoMode}`;
  if (key === last.lyricsKey) return;
  last.lyricsKey = key;

  const panel = els.lyricsPanel;
  const oldScroll = panel.scrollTop;
  panel.replaceChildren();

  if (!s.currentSong) {
    panel.append(el("div", "lyrics-empty", emptyLyricsHint(s)));
    last.songIndex = null;
    last.sectionIndex = null;
    return;
  }

  const song = s.currentSong;
  const list = el("div", "lyrics-list");
  let selectedBlock = null;
  song.sections.forEach((section, index) => {
    const selected = s.currentSectionIndex === index;
    const block = el("div", `section-block${selected ? " selected" : ""}`);
    const headingText = [section.label, section.version].filter(Boolean).join(" · ");
    if (headingText) block.append(el("h2", "section-heading", headingText));
    block.append(el("p", "section-lyrics", section.lyrics || ""));
    if (selected) selectedBlock = block;

    if (s.isAutoMode) {
      list.append(block);
    } else {
      const button = el("button", "section-button");
      button.type = "button";
      button.title = "Mark this part as what is currently playing";
      button.append(block);
      button.addEventListener("click", () => send({ type: "selectSection", index }));
      list.append(button);
    }
  });
  panel.append(list);

  if (s.currentSongIndex !== last.songIndex) {
    panel.scrollTop = 0;
  } else {
    panel.scrollTop = oldScroll;
    if (s.isAutoMode && s.currentSectionIndex != null && s.currentSectionIndex !== last.sectionIndex) {
      selectedBlock?.scrollIntoView({ block: "center", behavior: "smooth" });
    }
  }
  last.songIndex = s.currentSongIndex;
  last.sectionIndex = s.currentSectionIndex;
}

function renderCandidates(s) {
  const key = `${s.isAutoMode}|${s.currentSongIndex}|${s.candidates
    .map((candidate) => `${candidate.id}:${candidate.title}:${candidate.score}`)
    .join("|")}`;
  if (key === last.candidatesKey) return;
  last.candidatesKey = key;

  els.candidates.replaceChildren();
  for (const candidate of s.candidates) {
    const selected = s.currentSongIndex === candidate.id;
    const button = el("button", `candidate${selected ? " selected" : ""}`);
    button.type = "button";
    button.disabled = s.isAutoMode;
    button.title = s.isAutoMode ? "Turn off Auto-mode to choose a guess" : "Show this song's full lyrics";

    const top = el("div", "candidate-top");
    top.append(el("span", "candidate-title", candidate.title));
    top.append(el("span", "candidate-percent", `${Math.round(candidate.score * 100)}%`));
    const progress = el("div", "progress");
    const fill = el("div", "progress-fill");
    fill.style.width = `${Math.min(Math.max(candidate.score, 0), 1) * 100}%`;
    progress.append(fill);
    button.append(top, progress);
    button.addEventListener("click", () => send({ type: "selectSong", index: candidate.id }));
    els.candidates.append(button);
  }
}

function renderLanguageTabs(s) {
  const key = `${s.selectedLanguage}|${s.tracks.map((track) => track.name).join(",")}|${s.state}`;
  if (key === last.tabsKey) return;
  last.tabsKey = key;

  els.languageTabs.replaceChildren();
  const enabled = s.state === "idle" || s.state === "recording";
  s.tracks.forEach((track, index) => {
    const button = el(
      "button",
      `language-tab${index === s.selectedLanguage ? " selected" : ""}`,
      track.name
    );
    button.type = "button";
    button.disabled = !enabled;
    button.addEventListener("click", () => send({ type: "language", index }));
    els.languageTabs.append(button);
  });
}

function renderTranscript(s) {
  const track = s.tracks[s.selectedLanguage];
  const view = els.transcriptView;
  view.replaceChildren();
  if (!track) return;
  for (const chunk of track.chunks) view.append(el("p", "transcript-chunk", chunk));
  if (track.live) view.append(el("p", "transcript-live", track.live));
  view.scrollTop = view.scrollHeight;
}

function render() {
  if (!state) return;
  const s = state;

  // The browser mic is only used by the standalone server. A mirrored page listens
  // through the native app instead, so make sure no local capture is left running.
  if ((s.mirror || s.state === "idle") && audio.context) stopAudio();

  els.autoMode.checked = s.isAutoMode;

  const message = localError || s.errorMessage;
  if (message) {
    els.errorText.textContent = message;
    els.errorBar.classList.remove("hidden");
  } else {
    els.errorBar.classList.add("hidden");
  }

  let headline;
  if (s.currentSong) {
    headline = s.currentSong.title;
  } else if (s.songCount === 0) {
    headline = "No songs imported yet";
  } else if (s.state === "recording") {
    headline = "Not sure yet…";
  } else {
    headline = `${s.songCount} songs ready`;
  }
  els.songHeadline.textContent = headline;
  els.songHeadline.classList.toggle("empty", !s.currentSong);
  els.nextPart.textContent = `Next: ${s.nextSection || "—"}`;

  renderLyrics(s);
  renderCandidates(s);
  renderLanguageTabs(s);
  renderTranscript(s);

  const recording = s.state === "recording";
  els.recordLabel.textContent = recording ? "Stop" : "Record";
  els.recordIcon.innerHTML = recording ? STOP_ICON : MIC_ICON;
  els.recordButton.classList.toggle("recording", recording);
  els.recordButton.disabled =
    !(s.state === "idle" || s.state === "recording") || s.isImporting;

  if (s.status) {
    els.statusText.textContent = s.status;
    els.statusWrap.classList.remove("hidden");
  } else {
    els.statusWrap.classList.add("hidden");
  }

  if (s.serverAddress) {
    els.serverAddress.textContent = `Web: ${s.serverAddress}`;
    els.serverAddress.classList.remove("hidden");
  } else {
    els.serverAddress.classList.add("hidden");
  }

  els.importButton.disabled = s.state !== "idle" || s.isImporting;
  els.copyButton.disabled = s.isEmpty;
  els.clearButton.disabled = s.isEmpty || s.state !== "idle";
}

// MARK: - Interactions

els.autoMode.addEventListener("change", () => {
  send({ type: "auto", enabled: els.autoMode.checked });
});

els.recordButton.addEventListener("click", async () => {
  if (!state) return;
  if (state.mirror) {
    if (state.state === "recording") send({ type: "stop" });
    else if (state.state === "idle") send({ type: "start" });
    return;
  }
  if (state.state === "recording") {
    stopAudio();
    send({ type: "stop" });
    return;
  }
  localError = null;
  try {
    await startAudio();
    render();
    send({ type: "start" });
  } catch (error) {
    localError = error?.message || "Could not access the microphone.";
    render();
  }
});

els.importButton.addEventListener("click", () => els.fileInput.click());

els.fileInput.addEventListener("change", async () => {
  const file = els.fileInput.files?.[0];
  if (!file) return;
  localError = null;
  try {
    const response = await fetch("/api/import", {
      method: "POST",
      headers: { "Content-Type": "application/pdf" },
      body: file,
    });
    if (!response.ok) throw new Error(`Import failed (${response.status})`);
  } catch (error) {
    localError = error?.message || "Could not import the songbook.";
    render();
  }
  els.fileInput.value = "";
});

els.copyButton.addEventListener("click", async () => {
  if (!state) return;
  try {
    await navigator.clipboard.writeText(state.fullText);
  } catch (_) {
    const area = document.createElement("textarea");
    area.value = state.fullText;
    document.body.append(area);
    area.select();
    document.execCommand("copy");
    area.remove();
  }
});

els.clearButton.addEventListener("click", () => {
  localError = null;
  send({ type: "clear" });
});

window.addEventListener("keydown", (event) => {
  if (event.key.toLowerCase() !== "r" || event.metaKey || event.ctrlKey || event.altKey) return;
  const target = event.target;
  if (target && (target.tagName === "INPUT" || target.tagName === "TEXTAREA" || target.isContentEditable)) return;
  event.preventDefault();
  if (!els.recordButton.disabled) els.recordButton.click();
});

connect();
