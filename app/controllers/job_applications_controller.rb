# Where a job search lives. One row per place you applied; everything that then
# happened with them is a note underneath, in the order it happened.
#
# The index is deliberately the capture surface as well as the list: the common
# action during a search is "something just happened, write it down", and
# making that a two-page trip is how a tracker stops getting updated by week
# three. Pick the company from the dropdown or type a new one, dump the note,
# done.
class JobApplicationsController < ApplicationController
  before_action :authorize_user
  before_action :load_job,
    only: [:show, :update, :destroy, :merge, :rubric, :upload_note_image]

  # `status` filters the wall. Nothing means live — active and offers — which
  # is the "hide the rejected by default" the tracker is supposed to do.
  # `all`, or any single status, opens it back up.
  def index
    @filter = params[:status].presence&.to_s || "live"
    @query = params[:q].to_s.strip
    # Search RANKS, the status chips NARROW, and they compose.
    #
    # With a query the WHOLE board is searched once and narrowed in Ruby, where
    # searching the already-filtered scope would be the obvious thing. The
    # reason is the chips: each one prints a count, each one is a link that
    # keeps the query, and the count has to be the number of rows that link
    # actually lands on. Counting off the board instead promised "Rejected 8"
    # during a search that had one rejected match - a number that was true of
    # nothing on screen and wrong about where the link went.
    #
    # One pass answers both, so they cannot disagree.
    matched = (JobSearch.call(searchable_jobs, @query) if @query.present?)
    rows = (
      if matched
        matched.select { |job| in_filter?(job) }
      else
        filtered_jobs.includes(:notes, :transcripts).to_a
      end
    )
    # The stale read is off the NOTES - see JobApplication#stale? - so it is the
    # one narrowing that cannot be a WHERE. Both paths above have the rows and
    # their notes loaded by here, which is all it needs.
    @jobs = surface_interviews(narrow_staleness(rows))
    # JSON is the local job hunter asking what is already on the board so it
    # never applies to the same company twice. It wants the rows and nothing
    # else, so it returns before the page's own furniture is loaded.
    if request.format.json?
      return render json: { jobs: @jobs.map { |job| serialize(job) } }
    end

    @counts = status_counts(matched)
    @stale_count = stale_count(matched)
    # Counted here rather than added up in the view, for the same reason the
    # status counts are: the Live chip lands on the wall, the wall drops the
    # stale ones, and `active + offer` in the view could not know that - it
    # printed a number that was true of nothing on screen.
    @live_count = @counts["active"].to_i + @counts["offer"].to_i
    @live_count -= @stale_count if drop_stale?
    # Deliberately the whole live board, stale ones included. This is the
    # picker for "something just happened" - and a beat landing on a quiet row
    # is exactly what brings it back, so dropping it here would mean searching
    # for a row in order to revive it.
    @live_jobs = current_user.job_applications.live.order(:company).to_a
    @new_job = current_user.job_applications.new
    load_upcoming
    @in_play = JobApplication.in_play_for(current_user)
    @silence = JobApplication.silence_for(current_user)
    load_unfiled
  end

  # RECORDINGS WAITING TO BE FILED, and the sources that are no longer recorded.
  #
  # Here rather than on a page of their own because a recording nobody has
  # placed is a thing to DO, and this is the page that already says what those
  # are. The candidates are worked out per row: a booking mail that arrives
  # overnight makes an unanswerable recording answerable, and a list computed
  # when it landed would still be saying nobody knows.
  def load_unfiled
    @unfiled = current_user.job_transcripts.unfiled.ordered.to_a
    @unfiled_near = @unfiled.index_with { |transcript| Transcripts::Filing.candidates(transcript) }
    @skips = current_user.recording_skips.ordered.to_a
  end

  # Newest first. The page is read to answer "where is this now", and the answer
  # is the last thing that happened — putting it at the bottom of a long
  # application means scrolling past the history to find it.
  def show
    @notes = @job.notes.recent.to_a
    @transcripts = @job.transcripts.to_a
    @preps = @job.preps.to_a
    # What their own mail told him to prepare, found in the beats rather than
    # typed - see InterviewAsks.
    @asks = InterviewAsks.for(@job)
    # NOT through `@job.notes`. An unsaved note built into the association joins
    # the collection every reading on this page takes: it is the newest beat on
    # the row, it carries no tag, and the banner above the form read whose move
    # it was off it - so an application waiting on a reply said the ball was in
    # their court, under a form that had not been filled in yet.
    #
    # The dropdown opens on the beat the row is actually waiting for, which is
    # overwhelmingly the write-up of an interview that has just happened - that
    # is why the page is open. See `expected_next_tag`.
    @note = JobNote.new(occurred_at: Time.current, tag: @job.expected_next_tag)
    @merge_candidates = merge_candidates
    # Once for the page. Every beat carries the same picker, and asking for it
    # per note is the whole board loaded once per row of the timeline.
    @move_targets = move_targets(@job)
  end

  # The one form on the index does both halves of "pick a job, or name a new
  # one, then write the note". Which of the two happened is decided here rather
  # than by the browser, so it still works with the fieldset toggle broken and
  # there is only ever one endpoint to reason about.
  #
  # A company with nothing said about it yet is a perfectly good row — the note
  # is optional here, and required nowhere else.
  def create
    @job = pick_or_build_job
    return render_create_error(@create_error) if @job.nil?

    note = build_note(@job)
    return render_create_error(note.errors.full_messages.to_sentence, @job) if note && !note.save

    @job.touch_activity!

    respond_to do |format|
      format.html { redirect_to interview_path(@job), notice: created_notice(@job) }
      format.json { render json: serialize(@job).merge(note_id: note&.id), status: :created }
    end
  end

  def update
    if @job.update(job_params)
      respond_to do |format|
        format.html { redirect_to interview_path(@job) }
        format.json { render json: serialize(@job) }
      end
    else
      respond_to do |format|
        format.html {
          flash[:alert] = @job.errors.full_messages.to_sentence
          redirect_to interview_path(@job)
        }
        format.json { render json: { errors: @job.errors.full_messages }, status: :unprocessable_entity }
      end
    end
  end

  # Folds two rows into one. The model decides which is kept - jobhunt's, when
  # one of them is - so this may land somewhere other than the page it came from.
  # The rounds between applying and an answer: either ticked off, or rewritten
  # from what the company said their process is.
  #
  # One endpoint because they are one panel. The ticks arrive as a set of
  # checkboxes and the steps as a block of lines, and `ticking` is what tells
  # an unchecked box from an absent form - without it, a save with nothing
  # ticked and a request with no rubric in it at all look identical, and the
  # second one would clear the first one's work.
  def rubric
    steps = params.fetch(:rubric, {})
    @job.rubric_lines = steps[:lines] if steps.key?(:lines)
    @job.rubric_ticks = steps[:done] if steps.key?(:ticking)
    @job.save!
    redirect_to interview_path(@job)
  end

  # POST /interviews/:id/note_images - one picture, answered with the markdown
  # that shows it. The link is the short path below rather than the blob's own
  # signed URL, so the line stays readable while typing around it and does not
  # expire out of a note kept for months.
  def upload_note_image
    file = params.require(:file)
    return head(:unprocessable_entity) unless file.content_type.to_s.start_with?("image/")

    blob = ActiveStorage::Blob.create_and_upload!(
      io:           file,
      filename:     file.original_filename.to_s,
      content_type: file.content_type,
    )
    @job.note_images.attach(blob)
    attachment = @job.note_images_attachments.find_by!(blob: blob)
    render json: { markdown: "![Photo](#{interview_note_image_path(attachment.id)})" }
  end

  # GET /interviews/note_images/:id - a pasted picture, wherever a note links it.
  # Scoped to his own applications, so the path in a body can only ever reach a
  # picture he uploaded himself.
  def note_image
    attachment = ActiveStorage::Attachment.find_by!(
      id:          params[:id],
      name:        :note_images,
      record_type: JobApplication.name,
      record_id:   current_user.job_applications.select(:id),
    )
    redirect_to rails_blob_path(attachment.blob, only_path: true)
  end

  def merge
    other = current_user.job_applications.find(params[:other_id])
    labels = { @job.id => "##{@job.id}", other.id => "##{other.id}" }
    keep = @job.merge_with!(other)
    gone = labels.except(keep.id).values.first

    redirect_to interview_path(keep), notice: "Merged #{gone} into this one."
  end

  def destroy
    @job.destroy!

    redirect_to interviews_path, notice: "Removed #{@job.company}."
  end

  private

  # One failure path for both shapes. A redirect carrying a flash is unreadable
  # to anything that is not a browser, and the local job hunter needs to know
  # WHY a row it tried to write was refused.
  def render_create_error(message, job=nil)
    respond_to do |format|
      format.html {
        flash[:alert] = message if message.present?
        redirect_to(job ? interview_path(job) : interviews_path)
      }
      format.json { render json: { errors: Array(message) }, status: :unprocessable_entity }
    end
  end

  def load_job
    @job = current_user.job_applications.find(params[:id])
  end

  # Every other row, the same company first - that is where a duplicate always
  # is, but a name typed two ways ("JPMorgan Chase" / "JPMorganChase") isn't.
  def merge_candidates
    others = current_user.job_applications.where.not(id: @job.id).includes(:notes).order(:company, :id)
    same, rest = others.partition { |job| job.company.casecmp?(@job.company) }

    { "Same company" => same, "Everything else" => rest }.reject { |_, jobs| jobs.empty? }
  end

  # An id from the dropdown wins; otherwise the typed company becomes a new
  # application. Nil means the new one wouldn't save, and the caller bails.
  def pick_or_build_job
    chosen = current_user.job_applications.find_by(id: params[:job_application_id])
    return stamp_jobhunt_id(chosen) if chosen

    job = current_user.job_applications.new(job_params)
    return job if job.save

    @create_error = job.errors.full_messages.to_sentence
    nil
  end

  def created_notice(job)
    job.previously_new_record? ? "Tracking #{job.company}." : "Added to #{job.company}."
  end

  def filtered_jobs
    scope = current_user.job_applications.ordered
    return scope if @filter == "all"
    return scope.where(status: @filter) if JobApplication.statuses.key?(@filter)

    scope.live
  end

  # `stale` is not a status, so both `filtered_jobs` and `in_filter?` hand it
  # the live board and the staleness is read off that here.
  def narrow_staleness(rows)
    return rows.select(&:stale?) if @filter == "stale"
    return rows.reject(&:stale?) if @filter == "live" && drop_stale?

    rows
  end

  # Whether the live wall is the FRESH live wall.
  #
  # Not when something is being searched: typing a company is asking "where is
  # X", and a row going quiet is the likeliest reason to go looking for it.
  # Not for JSON either - that is the local job hunter asking what is already
  # on the board so it never applies to the same company twice, and a row it
  # cannot see is a company it will apply to again.
  def drop_stale?
    @query.blank? && !request.format.json?
  end

  # Everything, ranked by the query. `ordered` so a tie in score still falls
  # back to "what happened most recently", the way the unsearched wall does.
  def searchable_jobs
    current_user.job_applications.ordered.includes(:notes)
  end

  # jobhunt names the row it is adding a beat to, and `job_params` is ignored on
  # that branch - deliberately, because the rest of it is this board's to own:
  # the status, the role as he typed it, a logo he cropped. Its own job id is the
  # exception, since nothing here can know it and the row it lands on is often
  # one jobhunt did not open (the familiar files the ATS receipt first as often as not).
  #
  # FILLS A BLANK ONLY. Overwriting would let a second job at the same company
  # repoint an existing row at itself.
  def stamp_jobhunt_id(job)
    # `job_params` REQUIRES the key, and the note-only shape jobhunt posts to add
    # a beat to a row it already knows carries no `job_application` at all.
    return job if params[:job_application].blank?

    local = job_params[:jobhunt_job_id].presence
    job.update(jobhunt_job_id: local) if local && job.jobhunt_job_id.blank?
    job
  end

  # `filtered_jobs` in Ruby, for narrowing a set that has already been searched
  # and ranked. Re-running the filter in SQL would throw the ranking away.
  def in_filter?(job)
    return true if @filter == "all"
    return job.status == @filter if JobApplication.statuses.key?(@filter)

    JobApplication::LIVE_STATUSES.include?(job.status.to_sym)
  end

  # Where a beat on this page can be moved to, likeliest first: the row it is
  # on, then the other rows at the SAME COMPANY - which is the whole of why a
  # beat is ever on the wrong one - then the rest of the live board.
  #
  # A settled row is reachable only through its own company's block. Moving a
  # beat onto a rejected application is a real thing to want and a terrible
  # default, and the board holds far more closed rows than open ones.
  def move_targets(job)
    board = current_user.job_applications.order(:company, :id).to_a
    same = board.select { |row| row.company == job.company && row.id != job.id }
    seen = [job.id, *same.map(&:id)]
    rest = board.reject { |row| seen.include?(row.id) || row.dead? }
    [job, *same, *rest]
  end

  # What each chip prints. Off the board when nothing is being searched; off
  # the MATCHES when something is, so the number on a chip is the number of
  # rows tapping it shows.
  #
  # Sparse either way - `group(:status).count` omits a status nobody holds, and
  # the view reads it with `.to_i` for exactly that reason.
  def status_counts(matched)
    return current_user.job_applications.group(:status).count if matched.nil?

    matched.group_by(&:status).transform_values(&:size)
  end

  def stale_count(matched)
    rows = matched || current_user.job_applications.live.includes(:notes)
    rows.count(&:stale?)
  end

  # A booked interview outranks recency. It's the one thing on this page with a
  # deadline that isn't yours to move, and the wall is sorted by "what touched
  # this most recently", which will happily bury Thursday's interview under an
  # email you sent this morning.
  #
  # Not applied to a search: typing a company is asking "where is X", and the
  # answer to that is the ranking JobSearch just did.
  def surface_interviews(jobs)
    return jobs if @query.present?

    booked, rest = jobs.partition { |job| job.next_interview_at.present? }
    # One that has been and gone with nothing written about it stays in this
    # block rather than dropping into recency - see
    # JobApplication#unreported_interview_at. Below the ones still ahead,
    # because a slot you have to turn up to outranks one you only have to write
    # up, and newest first within that, since that is the one still fresh
    # enough to write.
    unwritten, rest = rest.partition { |job| job.unreported_interview_at.present? }

    booked.sort_by(&:next_interview_at) +
      unwritten.sort_by(&:unreported_interview_at).reverse +
      rest
  end

  # Two different obligations, and running them together is what made this
  # fiddly: an interview is an appointment you turn up to, a follow-up is a
  # message you owe. They read differently and they're kept apart, so a booked
  # interview never has to compete for a slot in a list of chases.
  #
  # An interview that has already happened leaves the CHASE strip — it's
  # history, and the timeline on the job is where history goes. It stays in the
  # booked one until something is written about it, which is the only thing
  # that makes it history; until then it is the thing most owed, and the strip
  # is already sorted soonest-first, so it sits at the top of its own accord.
  #
  # THREE strips now, and the new one is not a third flavour of the same thing.
  # Both of the originals read `follow_up_at`, so between them they could only
  # ever show a beat somebody had put a DATE on — and the beats that mean "your
  # move" mostly arrive without one. An availability request is the plainest
  # case: a task with no deadline attached, invisible above the fold, sitting on
  # the wall as an ordinary note between two things the company did.
  # `waiting_on_you_for` asks where the ball is instead, off the last beat.
  #
  # The chase list SUBTRACTS it. A dated availability note is one obligation, and
  # printing it in both strips reads as two.
  def load_upcoming
    notes = JobNote.follow_ups_for(current_user).includes(job_application: :notes).to_a
    booked, chases = notes.partition(&:scheduled?)
    @interviews = booked.select { |note|
      note.follow_up_at.future? || note.follow_up_at == note.job_application.unreported_interview_at
    }
    @waiting = JobNote.waiting_on_you_for(current_user).includes(:job_application).to_a
    @follow_ups = (chases - @waiting).first(5)
  end

  # The index's one form does both jobs at once, so the note fields arrive
  # alongside the application's — and they arrive whether or not anybody filled
  # them in. Nothing written and no tag chosen means they only wanted the
  # company. Picking a tag is itself the note, though: "Applied", on a date,
  # says everything without a sentence under it.
  def build_note(job)
    attrs = note_params
    tagged = attrs[:tag].present? && attrs[:tag].to_s != "note"
    return nil if attrs[:body].to_s.strip.blank? && !tagged

    job.notes.new(attrs)
  end

  def job_params
    params.require(:job_application).permit(
      :company,
      :role,
      :status,
      :color,
      :logo,
      :source,
      :url,
      :location,
      :pay,
      :known_as_lines,
      :jobhunt_job_id,
    )
  end

  def note_params
    return {} if params[:job_note].blank?

    params.require(:job_note).permit(
      :body,
      :summary,
      :tag,
      :occurred_at,
      :source,
      :url,
      :spoke_to,
      :duration_minutes,
      :follow_up_at,
      *JobNote::SENTIMENT.keys,
    )
  end

  def serialize(job)
    {
      id:          job.id,
      company:     job.company,
      role:        job.role,
      status:      job.status,
      color:       job.color,
      logo:        job.logo,
      source:      job.source,
      url:         job.url,
      location:    job.location,
      pay:         job.pay,
      note_count:  job.notes.size,
      # The recordings, so the local job hunter finds them in the call it
      # already makes rather than needing a list of its own. Named and counted
      # only - the conversation itself is a page of text and it is asked for by
      # id, one at a time, by whoever actually wants to read one.
      transcripts: job.transcripts.map { |transcript| outline(transcript) },
    }
  end

  def outline(transcript)
    {
      id:          transcript.id,
      title:       transcript.label,
      occurred_at: transcript.occurred_at,
      turn_count:  transcript.turns.size,
      # Has anybody been put on a side yet? Until something has, the turns are
      # a wall of text with nobody on it and there is nothing to read off them.
      placed:      transcript.speakers.present?,
    }
  end
end
