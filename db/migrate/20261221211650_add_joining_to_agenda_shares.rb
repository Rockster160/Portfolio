class AddJoiningToAgendaShares < ActiveRecord::Migration[8.0]
  def change
    # The calendar becomes theirs the moment they make their account.
    add_column :agenda_shares, :becomes_owner, :boolean, default: false, null: false
    # Where their invite to the iPhone app's TestFlight stands (AgendaTestflightWorker).
    add_column :agenda_shares, :testflight_state, :string
    add_column :agenda_shares, :testflight_note, :string
  end
end
