RSpec.describe "Spellbook sigil returning a Universal.case" do
  let(:user) { User.me }

  let!(:broadcast_spell) {
    user.spells.create!(
      name:       "BroadcastESP",
      attunement: "sigil()",
      enabled:    true,
      code:       'ret = Universal.return("ok")::Any',
    )
  }

  let!(:espled_spell) {
    user.spells.create!(
      name:       "ESPLED",
      attunement: "sigil()",
      enabled:    true,
      code:       <<-'ARCANA',
        f9caf = Universal.sigilParams({
          givenColor = Keyword.NamedArg("color")::String
          givenRgb = Keyword.NamedArg("rgb")::String
        })::Array
        initialColor = Boolean.or(givenColor, givenRgb)::String
        rgb = Universal.case(initialColor, {
          a1 = Keyword.When("Blue", {
            b1 = String.new("1,96,255")::String
          })::Any
          a2 = Keyword.When("Red", {
            b2 = String.new("180,15,10")::String
          })::Any
          a3 = Keyword.Else({
            b3 = String.new("0,40,150")::String
          })::Any
        })::String
        ret = Universal.return(rgb)::Any
      ARCANA
    )
  }

  after { broadcast_spell.destroy; espled_spell.destroy }

  it "succeeds on every repeated call, not every other one" do
    5.times do |i|
      exe = ::Arcana.cast(user, <<-'ARCANA', {})
        aff8c = Spellbook.ESPLED({
          y327c = Keyword.color("Blue")::String
        })::Any
      ARCANA
      expect(exe.ctx[:error]).to be_blank, "Run #{i + 1} failed: #{exe.ctx[:error]}"
    end
  end
end
