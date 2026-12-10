require "rails_helper"

RSpec.describe Jil::Methods::Date do
  let(:user) { FactoryBot.create(:user) }

  def run(lines)
    Jil::Executor.call(
      user,
      <<~JIL,
        blank = Global.get_cache("nothing", "here")::Date
        #{lines}
      JIL
    )
  end

  it "reads a date that was never set as false" do
    jil = run(
      <<~JIL,
        set = Global.ref(blank)::Boolean
        out = Global.return(set)::Boolean
      JIL
    )

    expect(jil.result).to be(false)
  end

  it "gives nothing back from a blank date's methods rather than raising" do
    jil = run(
      <<~'JIL',
        label = blank.format("%a %b %-d")::String
        later = blank.add(1, "days")::Date
        hour = blank.piece("hour")::Numeric
        out = Global.return("#{label}|#{later}|#{hour}")::String
      JIL
    )

    expect(jil.ctx[:error]).to be_blank
    expect(jil.result).to eq("||0")
  end

  it "logs an event with no timestamp at the current time" do
    freeze_time
    run(
      <<~JIL,
        logged = ActionEvent.create({
          named = ActionEventData.name("Deposit")::ActionEventData
          stamped = ActionEventData.timestamp(blank)::ActionEventData
        })::ActionEvent
      JIL
    )

    expect(ActionEvent.find_by(user: user, name: "Deposit").timestamp).to eq(Time.current)
  end
end
