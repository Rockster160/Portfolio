RSpec.describe Arcana::Runes::Spellbook do
  let(:user) { User.me }

  def arcana(code, input_data={})
    ::Arcana.cast(user, code, input_data)
  end

  # ── Named args passed to sigils ────────────────────────────────

  describe "named args in sigil casts" do
    let!(:sigil_spell) {
      user.spells.create!(
        name:       "TestNamedSigil",
        attunement: "sigil()",
        enabled:    true,
        code:       <<-'ARCANA',
          result = Universal.sigilParams({
            c = Keyword.NamedArg("color")::String
            s = Keyword.NamedArg("size")::Numeric
          })::Array
          *out = Universal.print("#{c} #{s}")::String
          ret = Universal.return(out)::Any
        ARCANA
      )
    }

    after { sigil_spell.destroy }

    it "passes named Keyword args as a hash to the sigil" do
      exe = arcana(<<-'ARCANA')
        result = Spellbook.TestNamedSigil({
          a1 = Keyword.color("blue")::String
          a2 = Keyword.size(42)::Numeric
        })::Any
      ARCANA
      expect(exe.ctx[:error]).to be_blank
      expect(exe.ctx.dig(:vars, :result, :value)).to eq("blue 42")
    end

    it "handles missing named args with type defaults" do
      exe = arcana(<<-'ARCANA')
        result = Spellbook.TestNamedSigil({
          a1 = Keyword.color("red")::String
        })::Any
      ARCANA
      expect(exe.ctx[:error]).to be_blank
      expect(exe.ctx.dig(:vars, :result, :value)).to eq("red 0")
    end

    it "handles all args missing" do
      exe = arcana(<<-'ARCANA')
        result = Spellbook.TestNamedSigil({})::Any
      ARCANA
      expect(exe.ctx[:error]).to be_blank
      expect(exe.ctx.dig(:vars, :result, :value)).to eq(" 0")
    end
  end

  # ── A called spell that fails ─────────────────────────────────

  describe "a called spell that ends in an error" do
    let!(:broken) {
      user.spells.create!(
        name:       "TestBrokenSigil",
        attunement: "sigil()",
        enabled:    true,
        code:       "x = Spellbook.NothingByThisName()::Any\n",
      )
    }

    after { broken.destroy }

    it "fails the calling cast with its error, still runs the rest, and reports it once", :aggregate_failures do
      allow(::Arcana::Errors).to receive(:report)

      exe = arcana(<<-'ARCANA')
        result = Spellbook.TestBrokenSigil({})::Any
        after = Universal.print("still ran")::String
      ARCANA

      expect(exe.ctx[:error]).to include("Undefined Method NothingByThisName")
      expect(exe.cast_log.reload.status).to eq("failed")
      expect(exe.ctx[:output]).to include("still ran")
      expect(::Arcana::Errors).to have_received(:report).once
    end
  end

  # ── Positional args still work ─────────────────────────────────

  describe "positional args in sigil casts" do
    let!(:sigil_spell) {
      user.spells.create!(
        name:       "TestPosSigil",
        attunement: "sigil()",
        enabled:    true,
        code:       <<-'ARCANA',
          result = Universal.sigilParams({
            a = Keyword.Item()::String
            b = Keyword.Item()::Numeric
          })::Array
          *out = Universal.print("#{a} #{b}")::String
          ret = Universal.return(out)::Any
        ARCANA
      )
    }

    after { sigil_spell.destroy }

    it "passes positional args via params array" do
      exe = arcana(<<-'ARCANA')
        result = Spellbook.TestPosSigil("hello", 99)::Any
      ARCANA
      expect(exe.ctx[:error]).to be_blank
      expect(exe.ctx.dig(:vars, :result, :value)).to eq("hello 99")
    end
  end

  # ── UPSPackage: the phone's `ups` invocation → the shipment parser ─

  describe "a sigil returning a Universal.case" do
    before {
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

    it "answers on every repeated call, not every other one" do
      5.times do |run|
        exe = arcana(
          <<-'ARCANA',
            result = Spellbook.ESPLED({
              y327c = Keyword.color("Blue")::String
            })::Any
          ARCANA
        )
        expect(exe.ctx[:error]).to be_blank, "Run #{run + 1} failed: #{exe.ctx[:error]}"
        expect(exe.ctx.dig(:vars, :result, :value)).to eq("1,96,255")
      end
    end
  end

  describe "Spellbook.UPSPackage" do
    include ActiveSupport::Testing::TimeHelpers

    # Noon UTC → midday in Denver, so "delivering today" doesn't straddle the
    # UTC-midnight boundary.
    around { |ex| travel_to(DateTime.new(2026, 8, 12, 18, 0, 0)) { ex.run } }

    before do
      allow(user).to receive(:me?).and_return(true)
      AmazonOrder.clear
      allow(MeCrystal).to receive(:get).and_call_original
      allow(MeCrystal).to receive(:get).with(:amazon_deliveries).and_return([])
      allow(AmazonOrder).to receive(:save)
      allow(AmazonOrder).to receive(:broadcast)
    end

    let(:text) {
      "UPS: 1ZXH04590371184662 delivering today 5:45 PM - 7:45 PM. " \
      "Leave with neighbor: ups.com/su/WGcxWDU0. Deliver another day: " \
      "ups.com/su/dmZYeUE1.  Reply STOP to cancel msgs"
    }

    # What the deployed `ups` attunement spell runs, shape for shape.
    def ups_code
      <<~'ARCANA'
        input = Universal.input_data()::Hash
        raw = input.get("ups")::String
        result = Spellbook.UPSPackage(raw)::Hash
      ARCANA
    end

    it "opens a delivery for a tracking-only text and returns it" do
      exe = arcana(ups_code, { "ups" => text })

      expect(exe.ctx[:error]).to be_blank
      expect(AmazonOrder.all.length).to eq(1)

      item = AmazonOrder.all.first
      expect(item.carrier).to eq(:ups)
      expect(item.tracking_number).to eq("1ZXH04590371184662")
      # Nothing in the text names the sender, so the row lands under its
      # tracking number for the user to rename — that IS the outcome.
      expect(item.name).to eq("1ZXH04590371184662")
      expect(item.delivery_date).to eq("2026-08-12")
      expect(item.time_range).to eq("5-7PM")

      returned = exe.ctx.dig(:vars, :result, :value)
      expect(returned[:tracking_number]).to eq("1ZXH04590371184662")
      expect(returned[:url]).to eq("https://www.ups.com/track?tracknum=1ZXH04590371184662")
    end

    it "does not touch User.me's deliveries for another user's spell" do
      allow(user).to receive(:me?).and_return(false)

      exe = arcana(ups_code, { "ups" => text })

      expect(AmazonOrder.all).to be_empty
      expect(exe.ctx[:error]).to be_present
    end
  end

  # ── WayfairPackage: the phone's `wayfair` invocation → the shipment parser ─

  describe "Spellbook.WayfairPackage" do
    include ActiveSupport::Testing::TimeHelpers

    around { |ex| travel_to(DateTime.new(2026, 8, 20, 18, 0, 0)) { ex.run } }

    before do
      allow(user).to receive(:me?).and_return(true)
      AmazonOrder.clear
      allow(MeCrystal).to receive(:get).and_call_original
      allow(MeCrystal).to receive(:get).with(:amazon_deliveries).and_return([])
      allow(AmazonOrder).to receive(:save)
      allow(AmazonOrder).to receive(:broadcast)
    end

    let(:text) {
      "Wayfair: Exciting news! Your order is out for delivery. " \
      "Track your desk here: https://www.wayfair.com/pXJxCqyzBM"
    }

    # What the deployed `wayfair` attunement spell runs, shape for shape.
    def wayfair_code
      <<~'ARCANA'
        input = Universal.input_data()::Hash
        raw = input.get("wayfair")::String
        result = Spellbook.WayfairPackage(raw)::Hash
      ARCANA
    end

    it "opens a delivery named for the product and returns it" do
      exe = arcana(wayfair_code, { "wayfair" => text })

      expect(exe.ctx[:error]).to be_blank
      expect(AmazonOrder.all.length).to eq(1)

      item = AmazonOrder.all.first
      expect(item.carrier).to eq(:wayfair)
      expect(item.name).to eq("desk")
      expect(item.source).to eq("Wayfair")
      expect(item.delivery_date).to eq("2026-08-20")

      returned = exe.ctx.dig(:vars, :result, :value)
      expect(returned[:custom_url]).to eq("https://www.wayfair.com/pXJxCqyzBM")
      # Nothing to send to a carrier tracking page — the short link is the link.
      expect(returned[:url]).to be_nil
    end

    it "does not touch User.me's deliveries for another user's spell" do
      allow(user).to receive(:me?).and_return(false)

      exe = arcana(wayfair_code, { "wayfair" => text })

      expect(AmazonOrder.all).to be_empty
      expect(exe.ctx[:error]).to be_present
    end
  end

  # ── USPSPackage: a Gmail USPS mail, via the `mail` invocation → the parser ─

  describe "Spellbook.USPSPackage" do
    include ActiveSupport::Testing::TimeHelpers

    around { |ex| travel_to(DateTime.new(2026, 11, 17, 18, 0, 0)) { ex.run } }

    before do
      allow(user).to receive(:me?).and_return(true)
      AmazonOrder.clear
      allow(MeCrystal).to receive(:get).and_call_original
      allow(MeCrystal).to receive(:get).with(:amazon_deliveries).and_return([])
      allow(AmazonOrder).to receive(:save)
      allow(AmazonOrder).to receive(:broadcast)
    end

    def usps_mail(subject:, html:)
      raw = ::Mail.new {
        from       "USPS <auto-reply@tracking.usps.com>"
        to         "someone@example.com"
        subject    subject
        message_id "<#{SecureRandom.hex(6)}@usps.test>"
        date       Time.current
        html_part {
          content_type "text/html; charset=UTF-8"
          body html
        }
      }.to_s

      ::Emails::StoreRaw.call(user: user, raw: raw)
    end

    # What the deployed `mail:action::usps` attunement spell runs, shape for shape.
    def usps_code
      <<~'ARCANA'
        input = Universal.input_data()::Hash
        emailId = input.get("id")::Numeric
        email = Email.find(emailId)::Email
        packages = Spellbook.USPSPackage(email)::Array
        count = packages.length()::Numeric
        found = Boolean.compare(count, ">", 0)::Boolean
        filed = Universal.if(found, {
          archived = email.archive(true)::Boolean
        }, {})::Any
      ARCANA
    end

    it "validates" do
      expect { ::Arcana::Validator.validate!(usps_code) }.not_to raise_error
    end

    it "opens a delivery from a tracking email and archives the mail" do
      email = usps_mail(
        subject: "USPS® Expected Delivery on Thursday, November 19, 2026 arriving by 9:00pm " \
                 "92055902673388000489875503",
        html:    "<p>Tracking Number: 92055902673388000489875503</p>" \
                 "<p>Package Shipped from: <strong>SHOPIFY</strong></p>",
      )

      exe = arcana(usps_code, { action: :usps, id: email.id })

      expect(exe.ctx[:error]).to be_blank
      item = AmazonOrder.all.sole
      expect(item.carrier).to eq(:usps)
      expect(item.name).to eq("SHOPIFY")
      expect(item.delivery_date).to eq("2026-11-19")
      expect(item.time_range).to eq("9PM")
      expect(item.email_ids).to eq([email.id])
      expect(email.reload).to be_archived
    end

    it "leaves a mail with no tracking number in the inbox" do
      email = usps_mail(subject: "Save on Priority Mail", html: "<p>Ship for less this season.</p>")

      exe = arcana(usps_code, { action: :usps, id: email.id })

      expect(exe.ctx[:error]).to be_blank
      expect(AmazonOrder.all).to be_empty
      expect(email.reload).not_to be_archived
    end

    it "does not touch User.me's deliveries for another user's spell" do
      allow(user).to receive(:me?).and_return(false)
      email = usps_mail(
        subject: "USPS® Expected Delivery",
        html:    "<p>Tracking Number: 92055902673388000489875503</p>",
      )

      exe = arcana(usps_code, { action: :usps, id: email.id })

      expect(AmazonOrder.all).to be_empty
      expect(exe.ctx[:error]).to be_present
    end
  end
  describe "distance" do
    it "measures in the mode passed as the fourth argument, and on the road without one" do
      book = user.address_book
      allow(user).to receive(:address_book).and_return(book)
      allow(book).to receive(:traveltime_seconds).and_return(900)

      code = <<~ARCANA
        walked = Spellbook.distance("Home", "Park", "", "walk")::Numeric
        driven = Spellbook.distance("Home", "Park", "")::Numeric
      ARCANA
      exe = arcana(code)

      expect(exe.ctx[:error]).to be_blank
      expect(book).to have_received(:traveltime_seconds).with("Park", "Home", at: nil, mode: "walk")
      expect(book).to have_received(:traveltime_seconds).with("Park", "Home", at: nil, mode: nil)
    end
  end
end
