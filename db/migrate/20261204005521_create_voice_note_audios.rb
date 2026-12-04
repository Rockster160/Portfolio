class CreateVoiceNoteAudios < ActiveRecord::Migration[7.1]
  def change
    create_table :voice_note_audios do |t|
      t.references :user, null: false, foreign_key: true
      t.string :session, null: false
      t.string :piece, null: false
      t.datetime :started_at, null: false
      t.float :duration, null: false, default: 0
      t.timestamps
      t.index [:session, :piece], unique: true
      t.index [:session, :started_at]
    end
  end
end
