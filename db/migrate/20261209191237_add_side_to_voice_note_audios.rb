class AddSideToVoiceNoteAudios < ActiveRecord::Migration[8.0]
  def change
    add_column :voice_note_audios, :side, :string
  end
end
