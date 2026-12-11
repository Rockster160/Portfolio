// Loads the real schema.txt through the editor's own parser and prints what it
// made of each method, for arcana_schema_spec.rb.
import { register } from "node:module";
import { readFileSync } from "node:fs";

// The editor's drag-and-drop helper wraps a browser-only library, and nothing
// here drags, so it's swapped for one that hands back what it was given.
register(
  "data:text/javascript," +
    encodeURIComponent(`
      export async function resolve(specifier, context, next) {
        if (specifier.endsWith("/sortable.js")) {
          return { url: "data:text/javascript,export default (x) => x", shortCircuit: true };
        }
        return next(specifier, context);
      }
    `),
);

globalThis.window = {};
const { default: Schema } = await import("../../app/javascript/arcana/schema.js");

// The per-person dropdowns (%HEARTHS%, %WHO%, ...) filled the way the server
// fills them: quoted names.
const text = readFileSync(new URL("../../app/service/arcana/schema.txt", import.meta.url), "utf8")
  .replace(/%[A-Z_]+%/g, '"Desk" "Whisper" "all"');
Schema.load(text);

const methods = Schema.all.flatMap((type) => [...type.singletons, ...type.instances]);
const find = (type, name) => methods.find((method) => method.type == type && method.name == name);
const sound = find("Familiar", "sound");

console.log(
  JSON.stringify({
    sound: {
      args: sound.stringArgs,
      count: sound.args().length,
      returns: sound.returntype,
    },
    // Anything that read a description in as arguments still has its `//` or
    // the `)::Cast` that closes the real signature in there.
    carrying: methods
      .filter((method) => /\/\/|\)::/.test(method.stringArgs || ""))
      .map((method) => `${method.type}.${method.name}`),
  }),
);
