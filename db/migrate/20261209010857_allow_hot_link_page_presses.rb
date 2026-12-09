class AllowHotLinkPagePresses < ActiveRecord::Migration[8.0]
  # A press from a hot link page comes from a browser, not a signed-in phone.
  def change
    change_column_null :app_device_submissions, :app_device_id, true
  end
end
