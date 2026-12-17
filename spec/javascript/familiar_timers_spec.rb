require "rails_helper"

# Familiar's timer chips in the corner of the screen: cancelling one, tapping
# one, and a wait that finishes without ringing.
RSpec.describe "Familiar timer chips" do
  let(:result) { JsRunner.output("spec/javascript/familiar_timers_runner.js") }

  # A cancel shows at once and waits in a queue that survives a reload, so a
  # wall screen with no connection still cancels: the chip only comes back when
  # the server turns the cancel down.
  describe "cancelling" do
    it "puts an × on every live chip, saying which timer it cancels" do
      expect(result["after_flash_clears"].first["closes"]).to be(true)
      expect(result["close_label"]).to eq("×")
      expect(result["close_aria"]).to eq("Cancel Quiet time")
    end

    it "takes the chip off at once with no connection, and keeps it off across a reload",
      :aggregate_failures do
      expect(result["offline_requests"]).to eq(["DELETE /familiar/timers/94"])
      expect(result["after_offline_cancel"]).to be_empty
      expect(result["after_offline_reload"]).to be_empty
    end

    it "sends the waiting cancel once the connection is back, saying when it was made",
      :aggregate_failures do
      expect(result["back_online_requests"].first).to eq("DELETE /familiar/timers/94")
      expect(result["back_online_body"]).to include("client_mutation_id", "client_pressed_at", "client_sent_clock")
      expect(result["after_back_online"]).to be_empty
    end

    # There is no toast in Familiar, so the chip coming back, flashed, IS the message.
    it "brings the timer back, flashed, when the server turns the cancel down", :aggregate_failures do
      expect(result["refused_requests"]).to eq(["DELETE /familiar/timers/94"])
      expect(result["after_refused_cancel"].sole).to include("id" => 94, "pending" => "cancel-failed")
    end

    it "settles back to an ordinary live chip once the flash is done" do
      expect(result["after_flash_clears"].first).to include("pending" => nil, "wired" => true, "closes" => true)
    end

    it "drops the chip when the DELETE lands" do
      expect(result["ok_requests"]).to eq(["DELETE /familiar/timers/94"])
      expect(result["after_ok_cancel"]).to be_empty
    end

    it "leaves nothing to cancel twice while the request is out", :aggregate_failures do
      expect(result["in_flight"]).to be_empty
      expect(result["second_cancel"]).to be(false)
      expect(result["second_cancel_requests"]).to be_empty
      expect(result["after_release"]).to be_empty
    end

    # Familiar::Timers.stop! broadcasts `archived`, and the familiar's own cancel
    # goes through it, so that has to clear the chip exactly as the × does.
    it "drops a chip the server says is archived" do
      expect(result["after_archived_broadcast"]).to be_empty
    end
  end

  describe "a pause with no connection" do
    it "shows paused at once and goes out with when it was tapped", :aggregate_failures do
      expect(result["offline_pause"]).to eq(["paused"])
      expect(result["offline_pause_body"]).to include("client_pressed_at", "client_mutation_id")
    end
  end

  # The screen that started a timer acts for it at zero, connection or not: the
  # end is reported keyed by its end time, a chained timer shows counting, and a
  # timer another screen started only rings.
  describe "a timer this screen started reaching zero" do
    it "reports the end once, for its own timer only", :aggregate_failures do
      expect(result["ended_queued"]).to eq(["/familiar/timers/96/ended"])
      expect(result["ended_body_end_at"]).to be(true)
    end

    it "starts the chained timer on the spot", :aggregate_failures do
      expect(result["chained_before"]).to eq("1:00")
      expect(result["chained_after"]).to match(/\A0:5\d\z/)
    end
  end

  # Pausing a ringing countdown parks it at zero with nowhere to go, so a tap
  # on one cancels it instead.
  describe "tapping a chip that is ringing" do
    it "cancels it rather than pausing it", :aggregate_failures do
      expect(result["ack_armed_while_ringing"]).to eq(["pointerdown"])
      expect(result["ringing_state"].length).to eq(1)
      expect(result["ringing_tap_requests"]).to eq(["DELETE /familiar/timers/94"])
      expect(result["after_ringing_tap"]).to be_empty
    end

    # Once the server has stamped `fired_at` there is an alarm to confirm, and
    # the confirm landing after the cancel must not put the chip back.
    it "still acknowledges the alarm when the server has caught up" do
      expect(result["fired_tap_requests"]).to eq(
        ["DELETE /familiar/timers/94", "POST /familiar/timers/94/confirm"],
      )
      expect(result["after_fired_tap"]).to be_empty
    end

    # A page opening, or its socket reconnecting, is nobody tapping.
    it "rings for a timer found ringing on load, until a tap acknowledges it", :aggregate_failures do
      expect(result["hydrated_ring_requests"]).to eq(["GET /familiar/timers"])
      expect(result["hydrated_ack_armed"]).to eq(["pointerdown"])
      expect(result["hydrated_tap_requests"]).to include("POST /familiar/timers/94/confirm")
    end
  end

  describe "tapping a chip that is still counting" do
    it "pauses it and keeps it on screen" do
      expect(result["running_tap_requests"]).to eq(["POST /familiar/timers/94/pause"])
      expect(result["after_running_tap"].sole["pending"]).to be_nil
    end

    # A tap belongs to the element the gesture started on, and one that
    # travelled is a drag or a scroll (chip_taps.js).
    it "doesn't count a drag across it as a tap" do
      expect(result["after_drag_requests"]).to be_empty
    end

    it "offers a rotation's answers instead of pausing it, and sends the one picked", :aggregate_failures do
      expect(result["rotation_tap_requests"]).to eq([])
      expect(result["rotation_menu"]).to eq([
        ["Rotated", nil],
        ["Done", "Puts Fold Laundry on TODO"],
        ["Skip", nil],
        ["Pause", nil],
      ])
      expect(result["rotation_answer_requests"]).to eq(["POST /familiar/timers/94/answer"])
      expect(result["rotation_menu_after_answer"]).to eq(0)
    end
  end

  # A wait holds the middle of a sequence ("play the nap sound in 5 minutes"),
  # flagged by Familiar::Timers::WAIT on the serialized timer. The chip shows
  # the delay is real, and at zero it has finished rather than gone off: the
  # client rings off `end_at`, ahead of the server, so it has to know beforehand.
  describe "a wait" do
    it "shows while it counts, like any other chip" do
      expect(result["counting"].sole).to include("state" => "running", "readout" => "4:00")
    end

    it "reaches zero on the plain chip, without ringing or arming anything to tap", :aggregate_failures do
      expect(result["wait_at_zero"].sole).to include("state" => "running", "icon" => "⏲", "readout" => "0:00")
      expect(result["wait_ack_armed"]).to be_empty
    end

    # A tap on a spent wait would DELETE a timer that has done its job, and the
    # server archives it as soon as the held step runs.
    it "takes no gestures once spent, and leaves when the server archives it", :aggregate_failures do
      expect(result["wait_at_zero"].sole["wired"]).to be(false)
      expect(result["wait_requests"]).to be_empty
      expect(result["after_archive"]).to be_empty
    end

    it "leaves an ordinary countdown ringing at zero" do
      expect(result["plain_ack_armed"]).to eq(["pointerdown"])
      expect(result["plain_at_zero"].sole).to include("state" => "fired", "icon" => "⏰")
    end

    # A spent wait sorts to the top of the stack until the archive arrives, and
    # must not swallow a real timer ringing beside it.
    it "stays silent beside a timer that is ringing, and lets that one ring", :aggregate_failures do
      expect(result["mixed_ack_after_wait"]).to be_empty
      expect(result["mixed_ack_after_plain"]).to eq(["pointerdown"])
      expect(result["mixed"].pluck("state")).to eq(%w[running fired])
    end
  end
end
