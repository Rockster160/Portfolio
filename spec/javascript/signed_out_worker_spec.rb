require "rails_helper"

# A worker opens its pages from kept copies, which look the same whether or not anyone is signed in.
# Every worker that keeps pages has to get past that (public/signed_out_worker.js; the Agenda and
# Familiar have their own specs).
RSpec.describe "Workers that keep pages, once signed out" do
  let(:results) { JsRunner.output("spec/javascript/signed_out_worker_runner.js") }

  { "chores" => "/chores/today", "lists" => "/lists", "timers" => "/timers", "games" => "/games" }.each do |name, path|
    describe name do
      let(:result) { results[name] }
      let(:sign_in_page) { "/login?return_to=#{CGI.escape(path)}" }

      it "goes to sign in, and opens the server's page once that's done", :aggregate_failures do
        expect(result["told"]).to be(true)
        expect(result["lapsed"]).to include(sign_in_page)
        expect(result["back"]).to include("back")
      end

      it "opens a page again that was already open and couldn't tell", :aggregate_failures do
        expect(result["fine_reopened"]).to eq(0)
        expect(result["reopened"]).to eq(["https://familiar.ardesian.com#{path}"])
      end

      it "keeps opening the kept copy offline, and when it's only that page that's refused", :aggregate_failures do
        expect(result["offline"]).to include("kept")
        expect(result["gone"]).to include("kept")
      end
    end
  end

  # A new worker that keeps pages has to have a way past being signed out too.
  it "covers every worker that answers page loads" do
    keeping = Rails.public_path.glob("*_worker.js").select { |file| file.read.include?("respondWith") }
    without = keeping.reject { |file| file.read.match?(/signed_out_worker\.js|SIGNED_OUT/) }

    expect(without.map { |file| file.basename.to_s }).to be_empty
  end
end
