class CreateRecordingTranscripts < ActiveRecord::Migration[7.1]
  def change
    create_table :recording_transcripts do |t|
      t.references :user, null: false, foreign_key: true
      t.integer :kind, null: false, default: 0
      t.integer :status, null: false, default: 0
      t.integer :version, null: false, default: 1
      t.string :session
      t.string :style
      t.references :byte_conversation, foreign_key: { on_delete: :nullify }
      t.references :job_application, foreign_key: { on_delete: :cascade }
      t.references :job_transcript, foreign_key: { on_delete: :nullify }
      t.references :job_note, foreign_key: { on_delete: :nullify }
      t.string :title
      t.datetime :started_at
      t.jsonb :result, null: false, default: {}
      t.string :error
      t.datetime :relayed_at
      t.datetime :finished_at
      t.timestamps
    end

    add_index :recording_transcripts, [:user_id, :session], unique: true, where: "session IS NOT NULL"
    add_index :recording_transcripts, :status

    # What a piece of notes was recorded for, so a session that never saved a
    # line still has a thread and a style to land in.
    add_column :voice_note_audios, :style, :string
    add_reference :voice_note_audios, :byte_conversation, foreign_key: { on_delete: :nullify }
  end
end
