require "rails_helper"

RSpec.describe Arcana::Runes::Date do
  let(:user) { FactoryBot.create(:user) }

  def run(lines)
    ::Arcana.cast(
      user,
      <<~ARCANA,
        blank = Crystal.read("nothing", "here")::Date
        #{lines}
      ARCANA
    )
  end

  it "reads a date that was never set as false" do
    casting = run(
      <<~ARCANA,
        set = Universal.ref(blank)::Boolean
        out = Universal.return(set)::Boolean
      ARCANA
    )

    expect(casting.result).to be(false)
  end

  it "gives nothing back from a blank date's methods rather than raising" do
    casting = run(
      <<~'ARCANA',
        label = blank.format("%a %b %-d")::String
        later = blank.add(1, "days")::Date
        hour = blank.piece("hour")::Numeric
        out = Universal.return("#{label}|#{later}|#{hour}")::String
      ARCANA
    )

    expect(casting.ctx[:error]).to be_blank
    expect(casting.result).to eq("||0")
  end

  it "logs an event with no timestamp at the current time" do
    freeze_time
    run(
      <<~ARCANA,
        logged = ActionEvent.create({
          named = ActionEventData.name("Deposit")::ActionEventData
          stamped = ActionEventData.timestamp(blank)::ActionEventData
        })::ActionEvent
      ARCANA
    )

    expect(ActionEvent.find_by(user: user, name: "Deposit").timestamp).to eq(Time.current)
  end
end
