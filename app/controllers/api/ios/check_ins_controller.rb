# What "open a check-in" lands on: the questions waiting for an answer, oldest
# first, and the mood check-in in the familiar thread when there are none.
class Api::Ios::CheckInsController < Api::Ios::BaseController
  def index
    summonses = current_user.summonses.unanswered.order(:created_at)
    conversation = Conversation.primary_for(current_user)
    mood_path = conversation ? "/?conversation_id=#{conversation.id}&check_in=1" : "/"
    render json: {
      summonses: summonses.map { |summons|
        {
          id:    summons.id,
          title: summons.question,
          url:   absolute("/summons/#{summons.id}"),
        }.merge(AppDevices::NotificationActions.for_summons(summons))
      },
      mood_url:  familiar_url(mood_path),
    }
  end
end
