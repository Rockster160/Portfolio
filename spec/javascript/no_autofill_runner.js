// Feeds tags and types through the real no-autofill rule and prints what each
// would be stamped with, as JSON for no_autofill_spec.rb. The rule is pure; the
// page wiring around it only decides which fields it's asked about.
import { autofillOffAttributes } from "../../app/javascript/src/no_autofill.js";

const out = {};

out.text = autofillOffAttributes("INPUT", "text");
out.untyped = autofillOffAttributes("INPUT", null);
out.email = autofillOffAttributes("INPUT", "email");
out.tel = autofillOffAttributes("INPUT", "tel");
out.search = autofillOffAttributes("INPUT", "search");
out.password = autofillOffAttributes("INPUT", "password");
out.textarea = autofillOffAttributes("TEXTAREA", null);
out.select = autofillOffAttributes("SELECT", null);
out.form = autofillOffAttributes("FORM", null);
out.hidden = autofillOffAttributes("INPUT", "hidden");
out.submit = autofillOffAttributes("INPUT", "submit");
out.checkbox = autofillOffAttributes("INPUT", "checkbox");

console.log(JSON.stringify(out));
