# A recording of one conversation with one employer. Nested under the job,
# always scoped through the current user's jobs — same rule as notes: an id
# from somebody else's search 404s rather than loading.
#
# A recording nobody has filed yet has the same page on its own
# (`/transcripts/:id`), scoped to its owner, with filing it at the top. Once
# filed, that address sends it on to the page under its interview.
class JobTranscriptsController < ApplicationController
  before_action :authorize_user
  before_action :load_job
  before_action :load_transcript, only: [:show, :update, :destroy, :tidy, :debrief, :clean]
  before_action :follow_filing, only: [:show, :update, :tidy, :debrief, :clean]

  # The page, or the conversation as data.
  #
  # JSON IS THE LOCAL JOB HUNTER READING THE CORRECTED VERSION. It pulls the
  # questions he was actually asked out of a recording and rebuilds his spoken
  # answers for the answer bank, and the one thing that work needs is which
  # turns are his - which is settled here, on the board, where he can also
  # correct it. It used to work that out again from its own copy of the file,
  # so the same recording was labelled twice by two different passes and the
  # corrected one had to be exported and re-dropped to get back here.
  #
  # Both versions of every turn ride along in the JSON rather than one chosen
  # here, because the two callers want different ones: an answer going into the
  # bank is the readable version, and a quote about how the answer was
  # delivered is the spoken one.
  # WHICH VERSION THE PAGE IS READING, in the URL rather than in a cookie or a
  # column. It is a way of looking at the recording and not a fact about it, so
  # it belongs where it can be linked, shared with himself, and left behind by
  # closing the tab.
  #
  # The spoken one is the default, because this page is the one place the turns
  # get corrected: a speaker moved, a misheard word read against what the
  # recorder wrote. Both of those are work on the words that were said, and
  # they are what somebody opening a transcript came to do. Reading it is the
  # other reason to be here and it is one click away.
  def show
    @clean = @transcript.cleaned? && params[:read].to_s == "clean"
    load_filing if @job.nil?
    respond_to do |format|
      format.html
      format.json { render json: conversation(@transcript) }
    end
  end

  # The whole upload, in one post: the words are read into turns, kept as a
  # file, and a pass over them starts on who was talking. Nothing is ASKED
  # about speakers, here or on the page - handing the recording over is the
  # whole instruction, and what it needs (a split into sides, or being told
  # which of its own labels is him) is something it can be read off rather than
  # a question for the person who just dropped it.
  #
  # A FILE OR A PASTE, and the one place that tells them apart is `Intake`.
  def create
    @transcript = Transcripts::Intake.call(@job, params[:job_transcript])
    if @transcript.nil?
      alert = "Pick a transcript file, or paste the words in."
      return redirect_to(interview_path(@job), alert: alert)
    end
    if @transcript.is_a?(RecordingTranscript)
      @job.touch_activity!
      return redirect_to(interview_path(@job), notice: "Transcribing the recording on the Mini.")
    end

    @job.touch_activity!
    redirect_to interview_transcript_path(@job, @transcript)
  rescue StandardError => e
    Rails.logger.warn("transcript upload failed: #{e.class}: #{e.message}")
    redirect_to interview_path(@job), alert: "Nothing in that could be read as a conversation."
  end

  # ONE SUBMIT FOR THE WHOLE PAGE. Naming the speakers and moving individual
  # turns onto the right one are the same job done at two scales, and they are
  # done while reading — so they post together rather than making him save a
  # name, scroll back, and save a turn.
  def update
    @transcript.update!(transcript_params) if params[:job_transcript].present?
    @transcript.rename_speakers!(open_hash(:speakers)) if params[:speakers].present?
    moved = @transcript.reassign!(open_hash(:turns))

    redirect_to @transcript.page_path,
      notice: moved.positive? ? "Saved. #{moved} turn#{"s" unless moved == 1} moved." : "Saved."
  end

  # Another pass over the words, asked for rather than repeated.
  #
  # It runs by itself when a recording lands, and the press is for the two
  # times that is not enough: the pass read the words before he had corrected
  # who was talking, and a conversation whose terms it did not know came back
  # with the same mishearing in thirty places. Both are better on a second
  # reading, and neither is worth paying for on every page load.
  def tidy
    TranscriptTidyWorker.perform_async(@transcript.id, true)
    redirect_to @transcript.page_path,
      notice: "Going back over the words. The page will say when it is done."
  rescue StandardError => e
    Rails.logger.warn("transcript tidy enqueue failed: #{e.class}: #{e.message}")
    redirect_to @transcript.page_path,
      alert: "That could not be started just now."
  end

  # How the conversation went, read back to him.
  #
  # It runs by itself once a recording has been split and its words mended, and
  # the press is for after he has corrected either of those: a reading that did
  # not know which half of the conversation was his, or one written off words
  # the recorder got wrong, is a reading of an interview he did not have.
  #
  # `true` because pressing it is the whole instruction - `Debrief.call`
  # refuses a recording it has already read unless it is asked twice.
  def debrief
    TranscriptDebriefWorker.perform_async(@transcript.id, true)
    redirect_to @transcript.page_path,
      notice: "Reading it back. The page will say when it is done."
  rescue StandardError => e
    Rails.logger.warn("transcript debrief enqueue failed: #{e.class}: #{e.message}")
    redirect_to @transcript.page_path,
      alert: "That could not be started just now."
  end

  # The readable version, written again.
  #
  # It runs by itself once the words have been mended, and the press is for
  # after he has corrected something: a cleaning made off a mishearing reads
  # as a sentence he meant, and one made before the speakers were split can
  # have taken his false start out of her question.
  def clean
    TranscriptCleanWorker.perform_async(@transcript.id, true)
    redirect_to @transcript.page_path,
      notice: "Cleaning it up. The page will say when it is done."
  rescue StandardError => e
    Rails.logger.warn("transcript clean enqueue failed: #{e.class}: #{e.message}")
    redirect_to @transcript.page_path,
      alert: "That could not be started just now."
  end

  def destroy
    @transcript.destroy!
    redirect_to interview_path(@job), notice: "Transcript removed."
  end

  private

  # `who` rather than a name, because that is the question being answered and a
  # name is not an answer to it: `Speaker 2` is nobody, and `Unknown` is two
  # different people. `speaker` rides along as what to CALL them, which is the
  # label where nobody has typed anything better.
  def conversation(transcript)
    {
      id:                 transcript.id,
      title:              transcript.label,
      occurred_at:        transcript.occurred_at,
      company:            @job&.company,
      job_application_id: @job&.id,
      job_note_id:        transcript.job_note_id,
      turns:              transcript.turns.map { |turn| spoken(transcript, turn) },
    }
  end

  # `clean` is absent on a turn that has none, rather than a copy of `text`.
  # The caller can then tell a turn the cleaning left alone from one it was
  # never run over, which is the difference between "he said it cleanly" and
  # "nobody has looked". An empty `clean` is present and empty on purpose: it
  # says the turn was nothing but noise.
  #
  # Only that key is conditional. `at` and `to` are nil on a pasted transcript
  # with no clock in it, and dropping them would change the shape of every
  # payload the local reader already handles.
  def spoken(transcript, turn)
    label = turn["speaker"].to_s
    said = {
      who:     side_of(transcript, label),
      speaker: transcript.name_for(label),
      at:      turn["at"],
      to:      turn["to"],
      text:    turn["text"],
    }
    turn.key?("clean") ? said.merge(clean: turn["clean"]) : said
  end

  def side_of(transcript, label)
    return :unknown if label == JobTranscript::UNKNOWN || transcript.speakers[label].blank?
    return :me if transcript.mine?(label)

    :them
  end

  # No job is the unfiled page.
  def load_job
    @job = params[:interview_id] ? current_user.job_applications.find(params[:interview_id]) : nil
  end

  def load_transcript
    @transcript = (@job ? @job.transcripts : current_user.job_transcripts).find(params[:id])
  end

  # Filed since the link to it was made: its page is under the interview now.
  def follow_filing
    return unless @job.nil? && @transcript.filed?

    redirect_to(@transcript.page_path(read: params[:read].presence))
  end

  # What filing it is chosen from: the interviews the clock suggests, then the
  # rest of the live ones.
  def load_filing
    @near = Transcripts::Filing.candidates(@transcript)
    @live_jobs = current_user.job_applications.live.order(:company).to_a
  end

  # `permit!` because the KEYS are the data: a speaker label is whatever the
  # recorder called them, so there is no list of allowed names to write down.
  # Nothing downstream trusts the shape - `rename_speakers!` reads two fields
  # and `reassign!` only writes against turn indexes that already exist.
  def open_hash(key)
    params[key].respond_to?(:permit!) ? params[key].permit!.to_h : params[key].to_h
  end

  def transcript_params
    return {} if params[:job_transcript].blank?

    params.require(:job_transcript).permit(:title, :occurred_at, :job_note_id)
  end
end
