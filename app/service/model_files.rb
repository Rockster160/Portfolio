# 3D model files: which ones the printer's slicer can take, and keeping one that
# was sent in a thread.
#
# A phone gives most of these no content type, or a wrong one, so the file name's
# extension decides what it is.
module ModelFiles
  module_function

  TYPES = {
    ".stl"  => "model/stl",
    ".3mf"  => "model/3mf",
    ".obj"  => "model/obj",
    ".step" => "model/step",
    ".stp"  => "model/step",
  }.freeze
  ZIP = ".zip".freeze

  # The web server refuses a request body much past this.
  MAX_UPLOAD_BYTES = 20.megabytes
  # One model, however it got here: downloaded from a link or out of a zip.
  MAX_BYTES = 100.megabytes

  def extension(name)
    ::File.extname(name.to_s).downcase
  end

  def model?(name)
    TYPES.include?(extension(name))
  end

  # A model, or a zip that may hold some.
  def accepts?(name)
    model?(name) || extension(name) == ZIP
  end

  def content_type(name)
    TYPES.fetch(extension(name), "application/zip")
  end

  # Nil when the upload can be kept, or what to tell the person.
  def rejection(upload)
    return "that file is empty" if upload.size.to_i.zero?
    return if upload.size.to_i <= MAX_UPLOAD_BYTES

    "model too large (max #{MAX_UPLOAD_BYTES / 1.megabyte}MB)"
  end

  def store(io:, name:)
    ::ActiveStorage::Blob.create_and_upload!(
      io:           io,
      filename:     name,
      content_type: content_type(name),
      identify:     false,
    )
  end

  # The model files on a message, in the order they were attached.
  def on(message)
    return [] unless message.files.attached?

    message.files.select { |file| accepts?(file.filename.to_s) }
  end

  # The files on the last message in the thread that brought any.
  def latest_in(conversation, within: 1.day)
    return [] if conversation.nil?

    scope = conversation.messages.outbound.where(created_at: within.ago..)
    scope = scope.where(id: ::ActiveStorage::Attachment.where(record_type: "Message").select(:record_id))
    message = scope.with_attached_files.reorder(created_at: :desc).detect { |row| on(row).any? }
    message ? on(message) : []
  end
end
