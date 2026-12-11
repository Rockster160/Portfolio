import SaveBtn from "./save_btn.js";
import Toast from "./toast.js";
import promptForArgs from "./run_args_modal.js";

window.onbeforeunload = function (evt) {
  if (formSubmitting || !formDirty) {
    return;
  } // window vars

  return "You have unsaved changes. Are you sure you want to leave?";
};

export const spellForm = document.querySelector("#spell_form");
export const spellNameField = document.querySelector("#spell_name");
export const isNewSpell = spellForm.classList.contains("new_spell");

// TODO:
// When new spell, and entered value for either prophecy or attunement:
//   Show message saying it will not cast until given a name and saved
export function setup() {
  // Add the `formDirty` getter/setter to window that has a magic callback
  Object.defineProperty(window, "formDirty", {
    get() {
      return window._formDirty;
    },
    set(value) {
      document.querySelector(".btn-save").classList.toggle("btn-dirty", value);
      window._formDirty = value;
    },
  });
  // Load code from text or local storage
  if (isNewSpell || window.load_code === undefined) {
    console.log(localStorage.getItem("arcana_code"));
    Statement.reloadFromText(localStorage.getItem("arcana_code"));
  } else {
    Statement.reloadFromText(window.load_code);
  }
  // Set up `record` as a helper to collect the necessary data without always passing it
  History.record = function () {
    if (History.add({ settings: formJson(), code: Statement.toCode() })) {
      formDirty = !History.noChange();
      console.log("Recorded: ", History.currentIdx);
      document.querySelector(".code-preview").innerHTML =
        Statement.toCode(true);
    }
  };

  History.record(); // Store initial state in history
  formDirty = false; // Initial load should not dirty the state
}

export function formJson() {
  const formData = new FormData(spellForm);
  const data = {};

  formData.forEach((value, key) => {
    if (key == "authenticity_token") {
      return;
    }
    if (key == "_method") {
      return;
    }
    data[key] = value;
  });

  return data;
}
export function setFormJson(json) {
  Object.entries(json).forEach(([key, value]) => {
    const field = spellForm.querySelector(`[name="${key}"]`);
    // debugger
    if (field) {
      field.value = value;
    }
  });
}

export function run() {
  runBtn.click();
}
export function save() {
  saveBtn.click();
}
export function undo() {
  const { settings, code } = History.undo();
  if (code === undefined || code === null) {
    return;
  }
  console.log("Undo", History.savedIdx, History.currentIdx);

  setFormJson(settings);
  Statement.reloadFromText(code);
  formDirty = !History.noChange();
}
export function redo() {
  const { settings, code } = History.redo();
  if (code === undefined || code === null) {
    return;
  }
  console.log("Redo", History.savedIdx, History.currentIdx);

  setFormJson(settings);
  Statement.reloadFromText(code);
  formDirty = !History.noChange();
}

export const saveBtn = new SaveBtn(document.querySelector(".btn-save"));
saveBtn
  .onClick(async () => {
    if (window.readonly) {
      Toast.error("Cannot save: this is a shared spell (read-only)");
      throw new Error("Cannot save shared spell");
    }
    formSubmitting = true;
    const code = Statement.toCode();
    if (isNewSpell && spellNameField.value.trim().length == 0) {
      localStorage.setItem("arcana_code", code);
      return;
    }

    const codeField = document.createElement("input");
    codeField.setAttribute("class", "arcana-temp-code");
    codeField.setAttribute("type", "hidden");
    codeField.setAttribute("name", "spell[code]");
    codeField.setAttribute("value", code);
    spellForm.appendChild(codeField);

    let formData = new FormData(spellForm);

    await fetch(spellForm.getAttribute("action"), {
      method:
        spellForm.querySelector("[name=_method]")?.value?.toUpperCase() ||
        spellForm.getAttribute("method"),
      body: formData,
      headers: { Accept: "application/json" },
    }).then(async function (res) {
      formSubmitting = false;
      document
        .querySelectorAll(".arcana-temp-code")
        .forEach((item) => item.remove());

      if (!res.ok) {
        // Leave formDirty set — the changes really are still unsaved, so the
        // unload warning and the dirty save button should both stay honest.
        const body = await res.json().catch(() => null);
        throw new Error(body?.errors?.join(" ") || `[SAVE] HTTP ${res.status}`);
      }

      formDirty = false;
      History.savedIdx = History.currentIdx;

      const json = await res.json();
      const toastMessage = document.createElement("span");
      toastMessage.classList.add("fa", "fa-check", "text-center");
      Toast.success(toastMessage, 2000);

      // It saved — these are things to know about, not reasons it didn't. A
      // prophecy naming an anchor that doesn't exist yet is a legitimate
      // half-finished state, so it says so and gets out of the way.
      (json.warnings || []).forEach((warning) => Toast.info(warning, 6000));

      if (isNewSpell && json.url) {
        window.location.href = json.url;
      }
    });
  })
  .onError(async (evt) => {
    // detail is the thrown Error. JSON.stringify on one yields "{}" because its
    // properties aren't enumerable, which is why failures used to read as empty.
    const message = evt.detail?.message || "[SAVE] Unknown Error";
    Toast.error(message);
    document.querySelector(".results .error").innerText = message;
  });

export const runBtn = new SaveBtn(document.querySelector(".btn-run"));
runBtn
  .onClick(async () => {
    const code = Statement.toCode();

    const argsStr = runBtn.btn?.dataset?.sigilArgs;
    let data = {};
    if (argsStr) {
      const spellName = runBtn.btn?.dataset?.spellName;
      const collected = await promptForArgs({ argsStr, spellName });
      if (collected === null) {
        return;
      } // User dismissed
      data = collected;
    }

    await fetch(runBtn.btn.getAttribute("href"), {
      method: "POST",
      body: JSON.stringify({ code: code, data: data }),
      headers: {
        "Content-Type": "application/json",
        Accept: "application/json",
      },
    }).then(function (res) {
      if (!res.ok) {
        throw new Error(
          `HTTP error! status: ${res.status} response: ${JSON.stringify(res)}`,
        );
      }
    });
  })
  .onError(async (evt) => {
    const message = evt.detail?.message || "[CAST] Unknown Error";
    Toast.error(message);
    document.querySelector(".results .error").innerText = message;
  });

const enabledCheckbox = document.querySelector(
  "input[name='spell[enabled]'][type=checkbox]",
);
if (enabledCheckbox) {
  function setEnabled() {
    document
      .querySelector(".disabled-label")
      .classList.toggle("hidden", enabledCheckbox.checked);
  }
  enabledCheckbox.addEventListener("change", setEnabled);
  setEnabled(); // Set initial state
}

spellNameField.addEventListener("change", () => {
  document.querySelector(".spell-name").innerText = spellNameField.value;
});
