# Records behind the phone's Progress widget. Namespaced because a gem already owns the
# top-level `ProgressBar`.
module Progress
  def self.table_name_prefix = "progress_"
end
