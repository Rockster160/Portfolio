// Where the words come from. Both sources do the same small job and nothing
// else: report the text of the utterance in progress as it grows, and start a
// fresh one when told the last has ended (`cut`). Deciding when an utterance
// has ended, and what it means, is the session's.
//
//   handlers.partial(text, runs) - the utterance so far, whole each time.
//     `runs` is it split by who said it, [{ speaker, text }], once the app is
//     telling speakers apart (`speakers`), and null otherwise. `speaker` is a
//     number from 1, or null for words it hasn't placed yet.
//   handlers.stopped(error) - it stopped on its own; `error` says why, if known

import { familiarHandler } from "../../../support/familiar_native";

function nativeHandler() {
  return familiarHandler();
}

function nativeCall(name, args = {}) {
  return nativeHandler().postMessage({ name, args });
}

// The app's own recognizer (VoiceListener.swift): on the phone, with the mic
// it already has permission for.
class NativeSource {
  constructor(handlers) {
    this.handlers = handlers;
    this.listening = false;
    this.onEvent = (event) => {
      const detail = event.detail || {};
      if (detail.type === "partial") {
        const runs = Array.isArray(detail.runs) ? detail.runs : null;
        this.handlers.partial(String(detail.text || ""), runs);
      }
      if (detail.type === "stopped") {
        this.listening = false;
        this.handlers.stopped(detail.error || null);
      }
    };
  }

  // `hints` are the words it should lean towards hearing: the pet's name, which
  // it has never heard of, and the phrases.
  async start(hints = []) {
    window.addEventListener("familiar:voice", this.onEvent);
    await nativeCall("voiceStart", { hints });
    this.listening = true;
  }

  // Answers once the new utterance has started, so nothing heard before it is
  // taken for part of it.
  async cut() {
    await nativeCall("voiceCut").catch(() => {});
  }

  stop() {
    window.removeEventListener("familiar:voice", this.onEvent);
    this.listening = false;
    nativeCall("voiceStop").catch(() => {});
  }

  // Starts telling who's speaking, by voice. Answers once it's ready, which
  // the first time means fetching the model. Rejects where it can't, including
  // an app build from before it could.
  speakers() {
    return nativeCall("voiceSpeakers", { on: true });
  }
}

// A browser's speech recognition, where there is one. It ends itself after a
// stretch of silence or a minute of talk, so it is restarted for as long as
// the session wants it.
class WebSource {
  constructor(handlers) {
    this.handlers = handlers;
    this.listening = false;
    this.base = 0;
    this.results = null;
  }

  start() {
    const Recognition = window.SpeechRecognition || window.webkitSpeechRecognition;
    const recognition = new Recognition();
    recognition.continuous = true;
    recognition.interimResults = true;
    recognition.lang = navigator.language || "en-US";
    recognition.onresult = (event) => {
      this.results = event.results;
      let text = "";
      for (let i = this.base; i < event.results.length; i++) text += event.results[i][0].transcript;
      this.handlers.partial(text.trim(), null);
    };
    recognition.onerror = (event) => {
      if (event.error === "not-allowed" || event.error === "service-not-allowed") {
        this.listening = false;
        this.handlers.stopped("Microphone not allowed");
      }
    };
    recognition.onend = () => {
      if (!this.listening) return;

      this.base = 0;
      this.results = null;
      try { recognition.start(); } catch (e) { this.handlers.stopped(null); }
    };
    this.recognition = recognition;
    this.listening = true;
    this.base = 0;
    recognition.start();
    return Promise.resolve();
  }

  async cut() {
    this.base = this.results ? this.results.length : 0;
  }

  speakers() {
    return Promise.reject(new Error("Speakers are told apart in the app"));
  }

  stop() {
    this.listening = false;
    try { this.recognition?.abort(); } catch (e) {}
  }
}

// The app's own recognizer is here, so listening can start without a tap.
export function nativeVoice() {
  return !!nativeHandler();
}

// The app records the sound of notes beside their transcript (VoiceRecorder),
// until told to stop, whatever happens to listening in between. Nothing in a
// browser, or in an app build from before it could.
export function recordNotes({ session, conversationId, style }) {
  if (!nativeHandler()) return;
  nativeCall("voiceRecord", { session, conversation_id: conversationId, style }).catch(() => {});
}

export function stopRecordingNotes() {
  if (!nativeHandler()) return;
  nativeCall("voiceRecordStop").catch(() => {});
}

// How to listen to a call the Mac asked about, pressed on Familiar's message
// (Familiar::CallAsk), handed to the app, which checks it's the device that asked.
export function answerCall({ device_id: device, call, call_answer: style }) {
  if (!nativeHandler()) return;
  nativeCall("voiceCallAnswer", { device, call, style }).catch(() => {});
}

// A button pressed on the Mac's call ask (CallWatcher.swift) that this page
// hasn't started on yet: "chat", "notes", "meeting" or "interview", or null.
export function takeCall() {
  if (!nativeHandler()) return Promise.resolve(null);
  return nativeCall("voiceCall").catch(() => null);
}

export function voiceAvailable() {
  return !!(nativeHandler() || window.SpeechRecognition || window.webkitSpeechRecognition);
}

// The app's recognizer when the app has one, else the browser's. An app build
// from before voice answers voiceStart with an error, and the browser's is
// tried instead.
export async function startSource(handlers, { hints = [] } = {}) {
  if (nativeHandler()) {
    const native = new NativeSource(handlers);
    try {
      await native.start(hints);
      return native;
    } catch (error) {
      native.stop();
      if (!/doesn't know/i.test(String(error?.message || error))) throw error;
    }
  }
  if (!(window.SpeechRecognition || window.webkitSpeechRecognition)) {
    throw new Error("Voice isn't available here");
  }
  const web = new WebSource(handlers);
  await web.start();
  return web;
}
