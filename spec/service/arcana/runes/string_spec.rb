RSpec.describe Arcana::Runes::String do
  include ActiveJob::TestHelper

  let(:execute) { ::Arcana.cast(user, code, input_data) }
  let(:user) { User.me }
  let(:code) { "" }
  let(:input_data) { {} }
  let(:ctx) { execute.ctx }

  # [Text]::textarea
  #   #new(Text)::String
  # [String]::text
  #   #new(Any)
  #   .match(String)
  #   .scan(String)::Array
  #   .split(String?)::Array
  #   .format(["lower" "upper" "squish" "capital" "pascal" "title" "snake" "camel" "base64"])
  #   .replace(String "with" String)
  #   .add("+" String)
  #   .length()::Numeric

  describe "[Text]" do
    context "new" do
      let(:code) {
        <<-ARCANA
          na887 = Text.new("Hello, world!")::Text
        ARCANA
      }

      it "sets the values of the variables inside the block and stores the print output" do
        expect_successful_arcana
        expect(ctx[:vars]).to match_hash({
          na887: { class: :Text, value: "Hello, world!" },
        })
        expect(ctx[:output]).to eq([])
      end
    end
  end

  describe "[String]" do
    context "new" do
      let(:code) {
        <<-ARCANA
          na887 = String.new("Hello, world!")::String
        ARCANA
      }

      it "stores the string" do
        expect_successful_arcana
        expect(ctx[:vars]).to match_hash({
          na887: { class: :String, value: "Hello, world!" },
        })
        expect(ctx[:output]).to eq([])
      end
    end

    context "match" do
      context "with matching" do
        let(:code) {
          <<-ARCANA
            na887 = String.new("Hello, world!")::String
            na885 = na887.match("Hello")::Boolean
          ARCANA
        }

        it "stores the string" do
          expect_successful_arcana
          expect(ctx[:vars]).to match_hash({
            na887: { class: :String, value: "Hello, world!" },
            na885: { class: :Boolean, value: true },
          })
          expect(ctx[:output]).to eq([])
        end
      end

      context "with similar" do
        let(:code) {
          <<-ARCANA
            na887 = String.new("Hello, world!")::String
            na885 = na887.match("hello")::Boolean
          ARCANA
        }

        it "stores the string" do
          expect_successful_arcana
          expect(ctx[:vars]).to match_hash({
            na887: { class: :String, value: "Hello, world!" },
            na885: { class: :Boolean, value: true },
          })
          expect(ctx[:output]).to eq([])
        end
      end

      context "with no match" do
        let(:code) {
          <<-ARCANA
            na887 = String.new("Hello, world!")::String
            na885 = na887.match("Goodbye")::Boolean
          ARCANA
        }

        it "does not store" do
          expect_successful_arcana
          expect(ctx[:vars]).to match_hash({
            na887: { class: :String, value: "Hello, world!" },
            na885: { class: :Boolean, value: false },
          })
          expect(ctx[:output]).to eq([])
        end
      end

      context "with text that isn't a valid pattern" do
        let(:code) {
          <<-ARCANA
            na887 = String.new("Transaction AIRGARAGE* (TEMP HOLD")::String
            na885 = na887.match("AIRGARAGE* (TEMP")::Boolean
            na886 = na887.match("Chore Mail AIRGARAGE* (TEMP")::Boolean
          ARCANA
        }

        it "matches it as plain text" do
          expect_successful_arcana
          expect(ctx[:vars]).to match_hash({
            na887: { class: :String, value: "Transaction AIRGARAGE* (TEMP HOLD" },
            na885: { class: :Boolean, value: true },
            na886: { class: :Boolean, value: false },
          })
        end
      end

      context "with regex" do
        let(:code) {
          <<-ARCANA
            na887 = String.new("[Backyard] has detected a person  2024/09/27 11:48:28")::String
            na885 = na887.match("/\\\\[?(\\\\w+)\\\\]? has detected (?:an? )?(\\\\w+)/i")::Array
          ARCANA
        }

        it "stores the string" do
          expect_successful_arcana
          expect(ctx[:vars]).to match_hash({
            na887: { class: :String, value: "[Backyard] has detected a person  2024/09/27 11:48:28" },
            na885: { class: :Array, value: ["[Backyard] has detected a person", "Backyard", "person"] },
          })
          expect(ctx[:output]).to eq([])
        end
      end
    end

    context "scan" do
      context "with text" do
        let(:code) {
          <<-ARCANA
            na887 = String.new("Hello, world!")::String
            na885 = na887.scan("Hello")::Array
          ARCANA
        }

        it "stores the string" do
          expect_successful_arcana
          expect(ctx[:vars]).to match_hash({
            na887: { class: :String, value: "Hello, world!" },
            na885: { class: :Array, value: ["Hello"] },
          })
          expect(ctx[:output]).to eq([])
        end
      end
    end

    context "split" do
      let(:code) {
        <<-ARCANA
          na887 = String.new("Hello, world!")::String
          na885 = na887.split("")::Array
        ARCANA
      }

      it "split" do
        expect_successful_arcana
        expect(ctx[:vars]).to match_hash({
          na887: { class: :String, value: "Hello, world!" },
          na885: { class: :Array, value: "Hello, world!".chars },
        })
        expect(ctx[:output]).to eq([])
      end
    end

    context "format" do
      let(:start_string) { "hello, World!" }

      [
        [:lower,   "hello, world!"],
        [:upper,   "HELLO, WORLD!"],
        [:squish,  "hello, World!", " hello, World!      "],
        [:capital, "Hello, world!"],
        [:pascal,  "HelloWorld"],
        [:title,   "Hello, World!"],
        [:snake,   "hello_world"],
        [:camel,   "helloWorld"],
        [:base64,  "aGVsbG8sIFdvcmxkIQ=="],
      ].each do |formatter, goal, from|
        context formatter.to_s do
          let(:code) {
            <<-ARCANA
              na887 = String.new("#{from || start_string}")::String
              na885 = na887.format("#{formatter}")::String
            ARCANA
          }

          it "format" do
            expect_successful_arcana
            expect(ctx[:vars]).to match_hash({
              na887: { class: :String, value: from || start_string },
              na885: { class: :String, value: goal },
            })
            expect(ctx[:output]).to eq([])
          end
        end
      end
    end

    context "replace" do
      context "replace with string" do
        let(:code) {
          <<-ARCANA
            na887 = String.new("Hello, world!")::String
            na885 = na887.replace("Hello", "Goodbye")::String
          ARCANA
        }

        it "works" do
          expect_successful_arcana
          expect(ctx[:vars]).to match_hash({
            na887: { class: :String, value: "Hello, world!" },
            na885: { class: :String, value: "Goodbye, world!" },
          })
          expect(ctx[:output]).to eq([])
        end
      end

      context "replace with regex" do
        let(:code) {
          <<-ARCANA
            na887 = String.new("Hello, world!")::String
            na885 = na887.replace("/Hello,?\\s* /", "")::String
          ARCANA
        }

        it "works" do
          expect_successful_arcana
          expect(ctx[:vars]).to match_hash({
            na887: { class: :String, value: "Hello, world!" },
            na885: { class: :String, value: "world!" },
          })
          expect(ctx[:output]).to eq([])
        end
      end
    end

    context "add" do
      let(:code) {
        <<-ARCANA
          na887 = String.new("Hello, world!")::String
          na885 = na887.add(" Goodbye, world!")::String
        ARCANA
      }

      it "add" do
        expect_successful_arcana
        expect(ctx[:vars]).to match_hash({
          na887: { class: :String, value: "Hello, world!" },
          na885: { class: :String, value: "Hello, world! Goodbye, world!" },
        })
        expect(ctx[:output]).to eq([])
      end
    end

    context "length" do
      let(:code) {
        <<-ARCANA
          na887 = String.new("Hello, world!")::String
          na885 = na887.length()::Numeric
        ARCANA
      }

      it "length" do
        expect_successful_arcana
        expect(ctx[:vars]).to match_hash({
          na887: { class: :String, value: "Hello, world!" },
          na885: { class: :Numeric, value: 13 },
        })
        expect(ctx[:output]).to eq([])
      end
    end
  end

  let(:user) { FactoryBot.create(:user) }

  describe ".hmac" do
    it "is the hex HMAC-SHA256 of the string, keyed with the argument" do
      code = <<~ARCANA
        body = String.new("hello")::String
        digest = body.hmac("key")::String
        out = Universal.return(digest)::String
      ARCANA

      expect(::Arcana.cast(user, code).result).to eq(
        OpenSSL::HMAC.hexdigest("SHA256", "key", "hello"),
      )
    end
  end

  describe "matching, searching and casting" do
    def value_of(code) = ::Arcana.cast(user, code, {}).ctx.dig(:vars, :r, :value)

    def expect_rows(rows)
      rows.each { |code, expected| expect(value_of(code)).to eq(expected), code }
    end

    it "match returns the first capture, all captures, named captures, or empty, by cast" do
      hello = "s = String.new(\"hello world\")::String\n"
      expect_rows([
        [hello + "r = s.match(\"hello (\\\\w+)\")::String", "world"],
        [hello + "r = s.match(\"hello (\\\\w+)\")::Array", ["hello world", "world"]],
        [hello + "r = s.match(\"hello (?<word>\\\\w+)\")::Hash", { "word" => "world" }],
        [hello + "r = s.match(\"xyz\")::String", ""],
      ])
    end

    it "contains? is a case-sensitive substring check" do
      expect_rows([
        ["s = String.new(\"hello world\")::String\nr = s.contains?(\"world\")::Boolean", true],
        ["s = String.new(\"hello world\")::String\nr = s.contains?(\"xyz\")::Boolean", false],
        ["s = String.new(\"Hello World\")::String\nr = s.contains?(\"hello\")::Boolean", false],
      ])
    end

    it "presence returns the value when present, nil when blank" do
      expect_rows([
        ["a = String.new(\"hello\")::String\nr = a.presence()::Any", "hello"],
        ["a = String.new(\"\")::String\nr = a.presence()::Any", nil],
      ])
    end

    # A lone trailing `"` with no opening quote is part of the value.
    it "strips quotes on a cast only when both ends are wrapped" do
      {
        'name:"X" notes:"Y"' => 'name:"X" notes:"Y"',
        '"wrapped"'          => "wrapped",
      }.each { |payload, expected|
        exe = ::Arcana::Casting.new(
          user,
          "d = Universal.input_data()::Hash\ns = d.get(\"payload\")::String\n",
          { payload: payload },
        )
        exe.execute_all
        expect(exe.ctx.dig(:vars, :s, :value)).to eq(expected), payload
      }
    end
  end
end
