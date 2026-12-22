// What a spoken utterance asks the voice session to do, besides carry words.
//
// Pure, so it can be specced without a microphone: the session hands it each
// utterance once a pause ends it, with the phrase lists from the account
// (User#familiar_voice), and acts on the one decision that comes back.
//
// A recognizer writes down what it heard, not what was meant, so a phrase
// matches by sound as well as by spelling, with case and punctuation dropped.
// How far that goes depends on the phrase:
//   - The command phrases (wait, send, clear, stop, notes) are everyday words a
//     recognizer spells right. They take one letter off at most, and only
//     between words that sound the same: "sent it" sends, and "paint it white"
//     is never a wait.
//   - The opener naming the pet is where a recognizer goes wrong most, because
//     a pet's name is no word it knows. It matches by sound, across however the
//     name got split up: "hey bite" is Byte, "hey sookie" is Suki, "hey como co"
//     is Kumoko.
// The words that are kept keep their own casing and punctuation, since those
// go to Familiar.

// Sounds a recognizer writes down that nobody means as a message: an utterance
// made only of these is dropped rather than sent for Familiar to puzzle over.
const FILLER = new Set(["um", "umm", "uh", "uhh", "hmm", "hm", "mm", "mhm", "ah", "er", "erm"]);

export function normalize(text) {
  return String(text || "")
    .toLowerCase()
    .replace(/[\u2019\u2018]/g, "'")
    .replace(/[^\p{L}\p{N}\s']/gu, " ")
    .replace(/\s+/g, " ")
    .trim();
}

// A rough key for how a word sounds: its consonants, spelled one way each, with
// the vowels after the first letter dropped. "byte", "bite" and "bait" all come
// out "bt". Close enough to match a misheard name, and only ever used beside an
// edit-distance limit so it can't match on sound alone.
export function soundOf(text) {
  let word = normalize(text).replace(/[^a-z]/g, "");
  if (!word) return "";

  word = word
    .replace(/^(kn|gn|pn|wr)/, (pair) => pair[1])
    .replace(/^x/, "s")
    .replace(/ph/g, "f")
    .replace(/tch/g, "X")
    .replace(/sch/g, "sk")
    .replace(/ch|sh/g, "X")
    .replace(/th/g, "0")
    .replace(/dg/g, "j")
    .replace(/ck/g, "k")
    .replace(/gh(?![aeiou])/g, "")
    .replace(/c(?=[eiy])/g, "s")
    .replace(/[cq]/g, "k")
    .replace(/x/g, "ks")
    .replace(/z/g, "s")
    .replace(/d/g, "t")
    .replace(/v/g, "f");
  const first = /[aeiouy]/.test(word[0]) ? "a" : word[0];
  const rest = word.slice(1).replace(/[aeiouyhw]/g, "");
  return (first + rest).replace(/(.)\1+/g, "$1");
}

// Letters to change, add or remove to turn one into the other.
function distance(a, b) {
  const row = Array.from({ length: b.length + 1 }, (_, i) => i);
  for (let i = 1; i <= a.length; i++) {
    let diagonal = row[0];
    row[0] = i;
    for (let j = 1; j <= b.length; j++) {
      const above = row[j];
      row[j] = Math.min(row[j] + 1, row[j - 1] + 1, diagonal + (a[i - 1] === b[j - 1] ? 0 : 1));
      diagonal = above;
    }
  }
  return row[b.length];
}

// A command word. Short words have to be exact: "on" and "in" are different.
function sameWord(said, want) {
  if (said === want) return true;
  if (said.length < 4 || want.length < 4) return false;

  return soundOf(said) === soundOf(want) && distance(said, want) <= 1;
}

// A name, compared with the spaces taken out, since a recognizer that doesn't
// know a word often hears two.
function soundsLike(said, want) {
  if (said === want) return true;

  return soundOf(said) === soundOf(want) && distance(said, want) <= Math.ceil(want.length / 3);
}

const KINDS = ["wait", "send", "clear", "stop", "notes", "meeting", "interview", "chat", "address"];

// What each way of taking notes keeps them as (Familiar::VoiceNotes::STYLES).
const NOTE_STYLES = ["notes", "meeting", "interview"];

// The account's lists, normalized, with `{name}` as this thread's pet.
export function compilePhrases(prefs, petName) {
  const name = normalize(petName);
  const out = {};
  KINDS.forEach((kind) => {
    const list = Array.isArray(prefs?.[kind]) ? prefs[kind] : [];
    out[kind] = list
      .map((phrase) => normalize(String(phrase).replace(/\{name\}/gi, name)))
      .filter(Boolean)
      // Longest first, so "send it" is taken whole before "send" would leave
      // the "it" behind.
      .sort((a, b) => b.split(" ").length - a.split(" ").length);
  });
  return out;
}

// The words a recognizer should be listening out for: the pet's name and every
// phrase, as typed. Handed to the phone's recognizer, which leans towards them.
export function listenFor(prefs, petName) {
  const name = String(petName || "").trim();
  const phrases = KINDS.flatMap((kind) => {
    const list = Array.isArray(prefs?.[kind]) ? prefs[kind] : [];
    return list.map((phrase) => String(phrase).replace(/\{name\}/gi, name).trim());
  });
  return [...new Set([name, ...phrases].filter(Boolean))];
}

// The utterance as tokens, each beside its normalized form.
function words(text) {
  return String(text || "")
    .trim()
    .split(/\s+/)
    .filter(Boolean)
    .map((raw) => ({ raw, norm: normalize(raw) }));
}

// Every spoken word, and which token it came from. A token that is only
// punctuation has none; one like "hey-byte" has two.
function spoken(list) {
  return list.flatMap((token, index) => {
    if (!token.norm) return [];
    return token.norm.split(" ").map((norm) => ({ norm, index }));
  });
}

function phraseWords(phrase) {
  return phrase.split(" ");
}

function allSame(said, want) {
  return said.length === want.length && said.every((w, i) => sameWord(w.norm, want[i]));
}

// The phrase from `list` the utterance ends with, and what's left before it.
function trailing(list, phrases) {
  const said = spoken(list);
  for (const phrase of phrases) {
    const want = phraseWords(phrase);
    if (want.length > said.length) continue;

    const tail = said.slice(said.length - want.length);
    if (!allSame(tail, want)) continue;

    const keep = list.slice(0, tail[0].index);
    return { phrase, rest: tidy(keep.map((w) => w.raw).join(" ")) };
  }
  return null;
}

// The name phrase the utterance opens with, and what's left after it. Tried
// over one more and one fewer word than the phrase has, for a name heard as
// two words or two words heard as one.
function leading(list, phrases) {
  const said = spoken(list);
  for (const phrase of phrases) {
    const want = phrase.replace(/ /g, "");
    const most = Math.min(said.length, phraseWords(phrase).length + 1);
    for (let count = Math.max(1, phraseWords(phrase).length - 1); count <= most; count++) {
      const head = said.slice(0, count);
      if (!soundsLike(head.map((w) => w.norm).join(""), want)) continue;

      const keep = list.slice(head[head.length - 1].index + 1);
      return { phrase, rest: tidyStart(keep.map((w) => w.raw).join(" ")) };
    }
  }
  return null;
}

function whole(list, phrases) {
  const said = spoken(list);
  return phrases.find((phrase) => allSame(said, phraseWords(phrase))) || null;
}

// "Add eggs, wait" leaves "Add eggs", not "Add eggs,".
function tidy(text) {
  return text.replace(/[\s,;:–—-]+$/u, "").trim();
}

// "Hey Byte, turn the lights on" leaves "turn the lights on". Only the
// separator goes: a sentence's own capital and punctuation stay.
function tidyStart(text) {
  return text.replace(/^[\s,;:.!?–—-]+/u, "").trim();
}

// The way of listening a phrase said alone asks for: notes in one of
// NOTE_STYLES, or chat. Null for anything else.
function listeningFor(list, phrases) {
  const style = NOTE_STYLES.find((kind) => whole(list, phrases[kind] || []));
  if (style) return { action: "notes", style, text: "" };
  if (whole(list, phrases.chat || [])) return { action: "chat", text: "" };
  return null;
}

// The decision for one utterance.
//
//   state.held     - a wait is holding what's been said
//   state.pending  - something said hasn't gone yet (held, or waiting to merge)
//   state.notes    - notes can be taken here (not on a hearth's one-shot mic)
//   state.settled  - notes are under way, so a way-of-listening phrase only
//                    counts said to Familiar by name: alone, it's part of them
//
// Returns { action, text, addressed } where action is one of:
//   stop  - end the session
//   notes - keep everything from here on as notes, as `style`: notes, a
//           meeting or an interview
//   chat  - send every pause to Familiar from here on instead
//   clear - drop what hasn't gone (scope "pending"), or take back the last
//           message when nothing is waiting (scope "last")
//   hold  - add `text` and hold until a send phrase
//   send  - add `text` and send now
//   add   - add `text`; it goes on this pause unless something is held
export function interpret(utterance, phrases, state = {}) {
  const list = words(utterance);
  if (spoken(list).every((w) => FILLER.has(w.norm))) return { action: "add", text: "", addressed: false };

  if (whole(list, phrases.stop)) return { action: "stop", text: "", addressed: false };
  const listening = state.notes && !state.settled && listeningFor(list, phrases);
  if (listening) return { ...listening, addressed: false };

  if (whole(list, phrases.clear)) {
    const scope = state.held || state.pending ? "pending" : "last";
    return { action: "clear", scope, text: "", addressed: false };
  }
  if (trailing(list, phrases.clear)) {
    return { action: "clear", scope: "pending", text: "", addressed: false };
  }

  let text = String(utterance).trim();
  let addressed = false;
  const named = leading(words(text), phrases.address);
  if (named) {
    addressed = true;
    text = named.rest;
    const asked = state.notes && listeningFor(words(text), phrases);
    if (asked) return { ...asked, addressed: true };
  }

  const waited = trailing(words(text), phrases.wait);
  if (waited) return { action: "hold", text: waited.rest, addressed };

  // A send phrase only means "send" while something is held. Otherwise "I'm
  // done" is a sentence, and the pause sends it anyway.
  if (state.held) {
    const sent = trailing(words(text), phrases.send);
    if (sent) return { action: "send", text: sent.rest, addressed };
  } else if (whole(words(text), phrases.send)) {
    return { action: "send", text: "", addressed };
  }

  return { action: "add", text, addressed };
}

// Utterances said across a held or merged message, as one message.
export function joinSaid(parts) {
  return parts
    .map((part) => String(part || "").trim())
    .filter(Boolean)
    .join(" ");
}

// The send phrase the hint names: the account's first, as it was typed.
export function hintPhrase(prefs) {
  const first = Array.isArray(prefs?.send) ? prefs.send.find(Boolean) : null;
  const phrase = String(first || "send").trim();
  return phrase.charAt(0).toUpperCase() + phrase.slice(1);
}
