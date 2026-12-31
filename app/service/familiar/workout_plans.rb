module Familiar
  # A person's workout plans (the plan on a trainer board, TrainerPlan) as the
  # talents reach them.
  module WorkoutPlans
    module_function

    # The key on the message the thread draws the card from.
    META = "workout_plan".freeze

    # The board named, or the one used last. Raises in words the pet can pass on.
    def resolve(user, name)
      boards = TrainerPlan.boards(user)
      raise "they have no workout plan yet - one is made on a Trainer board at /quests, in edit mode" if boards.empty?
      return boards.first if name.blank?

      wanted = name.to_s.squish.downcase
      board = boards.find { |candidate| candidate.name.downcase == wanted }
      board ||= boards.find { |candidate| candidate.name.downcase.include?(wanted) }
      board || raise("no workout plan called #{name.inspect} - they have #{boards.map(&:name).to_sentence}")
    end

    def summary(board)
      plan = TrainerPlan.new(board)
      days = plan.days
      upcoming = plan.next_day
      {
        name:       board.name,
        url:        Familiar::AppPages.url_for("/quests/#{board.id}"),
        days_done:  days.count(&:done?),
        days_total: days.size,
        done_today: today(plan),
        next_day:   (describe(upcoming) if upcoming),
      }.compact
    end

    def describe(day)
      "Day #{day.number} (#{day.section}): #{day.name}"
    end

    def post!(conversation:, user:, board:)
      message = conversation.messages.create!(
        user:         user,
        direction:    :inbound,
        state:        :delivered,
        body:         board.name,
        metadata:     { "kind" => "familiar", "source" => META, META => { "board_id" => board.id } },
        delivered_at: Time.current,
      )
      Familiar::ActivityChip.broadcast(user, message)
      message
    end

    def today(plan)
      day = plan.current_day
      describe(day) if day&.done?
    end
  end
end
