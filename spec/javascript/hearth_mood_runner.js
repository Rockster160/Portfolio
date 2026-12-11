// What the hearth does with a mood held from Arcana (Familiar.mood): no bubble, and
// the pet holding its face for each pet, under the mood's own key, until it is
// resolved. Printed as JSON for hearth_mood_spec.rb.

import esbuild from "esbuild";
import { fileURLToPath } from "url";

const built = await esbuild.build({
  stdin: {
    contents: `export { initHearthOmen } from "./hearth_omen";`,
    resolveDir: fileURLToPath(new URL("../../app/javascript/src/pages/familiar/", import.meta.url)),
  },
  bundle: true,
  format: "esm",
  write: false,
  logLevel: "silent",
});

globalThis.window = { setTimeout: () => 0, setInterval: () => 0 };
globalThis.clearInterval = () => {};

const { initHearthOmen } = await import(
  "data:text/javascript;base64," + Buffer.from(built.outputFiles[0].text).toString("base64")
);

const holds = new Map();
const hero = {
  setExpression: () => {},
  holdExpression: (key, face, strength) => holds.set(key, { face, strength }),
  releaseExpression: (key) => holds.delete(key),
  restExpression: () => {},
};
const bubble = { hidden: true, textContent: "", dataset: {}, removeAttribute() {} };
const omen = initHearthOmen({ bubble, hero, tags: ["whisper"] });

const busy = {
  key: "busy", body: "", hearth_only: true, groups: ["Whisper"], strength: 60,
  faces: { byte: "nerd", moss: "happy" },
};
const elsewhere = { ...busy, key: "garage", groups: ["Garage"] };
const out = {};

omen.setOmens([busy, elsewhere]);
out.held = Object.fromEntries(holds);
out.bubbleHidden = bubble.hidden;

omen.setOmens([
  busy,
  { key: "gate", body: "Gate open", hearth_only: true, groups: ["Whisper"], faces: { byte: "sleeping" } },
]);
out.with_omen = { bubble: bubble.textContent, held: Object.fromEntries(holds) };

omen.setOmens([]);
out.resolved = Object.fromEntries(holds);

process.stdout.write(JSON.stringify(out, null, 2));
