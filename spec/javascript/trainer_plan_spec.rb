require "rails_helper"

# A trainer board's plan runs on the phone: days ticked off in any order, each
# logging its workout. These drive the real modules in node.
RSpec.describe "the trainer plan (JS-side)" do
  let(:out) { JsRunner.output("spec/javascript/trainer_plan_runner.js", symbolize: true) }

  it "logs the day's workout for as long as it runs" do
    expect(out[:startsOn]).to eq(1)
    expect(out[:firstHook]).to include(kind: "event", name: "Workout", notes: "Strength")
    expect(out[:firstHook][:data]).to eq(source: "trainer", Duration: 20)
    expect(out[:finishedToday]).to be(true)
    expect(out[:keptAfterPrune]).to eq(1)
  end

  it "stays on the day ticked today and moves on tomorrow" do
    expect(out[:staysToday]).to eq(1)
    expect(out[:tomorrow]).to eq(2)
    expect(out[:twice]).to be_nil
  end

  it "takes the log back with a tick taken back the same day, and not later" do
    expect(out[:undo]).to eq(reversed: true, progress: { done: 0, total: 4, percent: 0 }, finished: false)
    expect(out[:untickedLater]).to eq(entry: nil, stillLogged: true)
  end

  it "counts a day done at any amount, logging only what was done" do
    expect(out[:fiveMinutes]).to eq(5)
    expect(out[:rested]).to be_nil
    expect(out[:restDayHooks]).to eq([])
  end

  it "never holds the plan at a skipped day" do
    expect(out[:afterSkip]).to eq(3)
    expect(out[:skippedLast]).to eq(1)
  end

  it "ticks the day when its workout is finished set by set, and unticks it when reopened" do
    expect(out[:ticksDay]).to eq(4)
    expect(out[:reopenedDone]).to be(false)
    expect(out[:unfinishable]).to be_nil
  end

  it "copies a section under the next number, and drops a deleted workout's days" do
    expect(out[:copied]).to eq(name: "Week 2", workouts: ["a", "rest"], freshIds: true)
    expect(out[:withoutA]).not_to include("a")
  end

  it "plays YouTube, Vimeo and video files, and opens or refuses the rest", :aggregate_failures do
    youtube = "https://www.youtube-nocookie.com/embed/TOXmdZ35CH0?playsinline=1&autoplay=1&rel=0"
    videos = out[:videos].transform_keys(&:to_s)
    expect(videos["https://www.youtube.com/watch?v=TOXmdZ35CH0&utm_source=chatgpt.com"]).to eq(
      kind: "embed", src: youtube, link: "https://www.youtube.com/watch?v=TOXmdZ35CH0",
    )
    expect(videos["youtu.be/TOXmdZ35CH0?t=1m30s"][:src]).to eq("#{youtube}&start=90")
    expect(videos["https://m.youtube.com/shorts/TOXmdZ35CH0"][:src]).to eq(youtube)
    expect(videos["https://vimeo.com/76979871"][:src]).to start_with("https://player.vimeo.com/video/76979871?")
    expect(videos["https://example.com/move.mp4"][:kind]).to eq("file")
    expect(videos["https://example.com/page"][:kind]).to eq("link")
    expect(videos.values_at("javascript:alert(1)", "just words", "")).to eq([nil, nil, nil])
  end
end
