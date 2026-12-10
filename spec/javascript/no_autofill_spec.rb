require "rails_helper"

# Every field on the site is told not to take browser or password-manager
# suggestions, so a saved username or address never lands in a chore name or
# covers a picker. Sign-in and sign-up are the forms that keep them.
RSpec.describe "Autofill off across the site" do
  let(:result) { JsRunner.output("spec/javascript/no_autofill_runner.js") }
  let(:off) {
    {
      "autocomplete"   => "off",
      "data-1p-ignore" => "true",
      "data-lpignore"  => "true",
      "data-bwignore"  => "true",
      "data-form-type" => "other",
    }
  }

  it "turns off suggestions and password managers on every field that takes text" do
    ["text", "untyped", "email", "tel", "search", "textarea", "select"].each { |field|
      expect(result[field]).to eq(off), "#{field} was #{result[field].inspect}"
    }
  end

  # Browsers ignore "off" on a password field and fill the saved password anyway.
  it "marks a password field as a new password, which browsers do respect" do
    expect(result["password"]).to eq(off.merge("autocomplete" => "new-password"))
  end

  it "turns it off on the form as well" do
    expect(result["form"]).to eq("autocomplete" => "off")
  end

  it "leaves fields alone that have nothing to fill" do
    expect(result.values_at("hidden", "submit", "checkbox")).to all(be_nil)
  end
end
