require "rails_helper"

# The page's start-up wires its listeners first and then waits on the service
# worker. Any listener that fires during that wait (the app coming back to the
# foreground, Settings opening) runs refreshNotifyBtn, so whatever it reads has
# to exist before the first wait, or the repaint throws on a `const` that hasn't
# been reached yet.
RSpec.describe "Familiar notifications hint" do
  let(:lines) { Rails.root.join("app/javascript/src/pages/familiar/index.js").read.lines }

  def line_of(pattern)
    lines.index { |line| line.match?(pattern) }
  end

  it "declares the hints before start-up first waits on anything" do
    declared = line_of(/\bconst NOTIFY_HINTS\b/)
    first_wait = line_of(/^  (?:const \w+ = )?await /)

    expect(declared).to be_present
    expect(first_wait).to be_present
    expect(declared).to be < first_wait
  end
end
