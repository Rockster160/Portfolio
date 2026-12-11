namespace :familiar do
  # Features are an allow-list, which means "why can't she do that?" is a real
  # question with a real answer. This prints it.
  #
  #   bx rails familiar:features            — everyone with a Familiar thread
  #   bx rails familiar:features[eve]       — one person
  desc "Show which Familiar features each person holds"
  task :features, [:username] => :environment do |_t, args|
    scope = User.where(id: Conversation.where(mode: :familiar).select(:user_id))
    scope = scope.by_username(args[:username]) if args[:username].present?
    people = scope.order(:id).to_a

    if people.empty?
      puts args[:username].present? ? "No Familiar user named #{args[:username]}." : "Nobody has a Familiar thread yet."
      next
    end

    features = Familiar::Features.all
    width    = features.map { |f| f.to_s.length }.max
    puts "core (timers, lore, reminders, dispel, stash, rituals, weather) is always on.\n\n"

    people.each { |user|
      held = Familiar::Features.enabled_for(user)
      puts "#{user.username} (##{user.id})"
      features.each { |feature|
        mark = held.include?(feature) ? "on " : "OFF"
        puts "  #{mark}  #{feature.to_s.ljust(width)}  #{Familiar::Features.label_for(feature)}"
      }
      talents = Familiar::Talents.function_schemas(user: user).length
      puts "  -> #{talents} of #{Familiar::Talents.all.length} talents offered\n\n"
    }
  end
end
