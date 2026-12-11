require "rails_helper"

# The editor page carries the whole Arcana vocabulary inline as `window.load_schema`.
# Gating it is only worth anything if the gate survives the round trip to the
# page — and the read-only shared case is where a naive filter breaks the editor
# outright, because arcana/schema.js dereferences `types[name]` without a guard.
RSpec.describe "Arcana schema access", type: :request do
  let(:owner) { User.me }
  let(:other) { create(:user) }

  def sign_in_as(target)
    target.update!(password: "password123", password_confirmation: "password123")
    post login_path, params: { user: { username: target.username, password: "password123" } }
  end

  def owner_spell(code)
    Spell.create!(user: owner, name: "Drive", attunement: "incant:drive", code: code, enabled: true)
  end

  it "offers the owner-only classes to the owner's editor" do
    sign_in_as(owner)
    get arcana_spell_path(owner_spell("// noop"))

    expect(response.body).to include("[Tesla]")
    expect(response.body).to include("[Mac]")
  end

  it "withholds them from someone else's editor" do
    sign_in_as(other)
    get new_arcana_spell_path

    expect(response.body).not_to include("[Tesla]")
    expect(response.body).not_to include("[Mac]")
  end

  # She is already looking at the code that names the class; keeping the
  # definition is what lets the page draw it.
  it "keeps a class the shared spell on screen uses and withholds the rest", :aggregate_failures do
    spell = owner_spell("nav = Tesla.navigate(dest)::Boolean")
    spell.shared_spells.create!(user: other)
    sign_in_as(other)

    get arcana_spell_path(spell)

    expect(response).to have_http_status(:ok)
    expect(response.body).to include("[Tesla]")
    expect(response.body).not_to include("[Mac]")
  end

  # Whatever the schema's comments contain reaches the page as the same text:
  # a quote, a backtick or a closing script tag in a description can't end the
  # string early and leave the editor with no schema at all.
  it "carries the schema whole, whatever characters its descriptions use" do
    tricky = "[Text]\n  #shout(String) // say `it` loud, \"quoted\", ${not} </script> & more\n"
    allow(Arcana::Schema).to receive(:for).and_return(tricky)
    sign_in_as(owner)

    get arcana_spell_path(owner_spell("// noop"))

    carried = response.body[/window\.load_schema = (.+?);\n/, 1]
    expect(JSON.parse(carried)).to end_with(tricky)
  end
end
