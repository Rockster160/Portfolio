# When each app's TestFlight build stops opening: Apple ends every build 90 days after its upload.
# The app's bin/testflight reports its newest build's end on each run, replacing the one before,
# and bin/release clears it once the App Store has the app. Two weeks before the end, while no
# newer build has replaced it, the Claude list gets a row saying so, which comes off with the
# next build or release.
class AppDevices::BuildExpiry
  LIST = AppDevices::Installs::LIST
  WARN_BEFORE = 14.days

  def initialize(user, app)
    @user = user
    @app = AppDevice.app_named(app)
  end

  def uploaded!(expires_at)
    ends = Time.zone.parse(expires_at.to_s) if expires_at.present?
    raise ArgumentError, "expires_at isn't a time" if ends.nil?

    # In UTC and to the second, so the same build reported again compares equal.
    ends = ends.utc.change(usec: 0)
    return ends if ends == current

    take_back
    DataStorage[storage_key] = ends.iso8601
    warn_at = [ends - WARN_BEFORE, Time.current].max
    BuildExpiryWorker.perform_at(warn_at, @user.id, @app.to_s, ends.iso8601)
    ends
  end

  def released!
    take_back
    DataStorage[storage_key] = nil
  end

  # Only for the build it was scheduled for: a newer one has its own warning coming.
  def due!(expires_at)
    ends = Time.zone.parse(expires_at.to_s)
    return if ends.nil? || ends != current

    list&.ensure_item(row(ends))
  end

  def current
    stored = DataStorage[storage_key].presence
    Time.zone.parse(stored) if stored
  end

  private

  def take_back
    ends = current
    list&.remove(row(ends)) if ends
  end

  def storage_key = :"#{@app}_testflight_expires_at"

  def list
    @list ||= @user.list_by_name(LIST)
  end

  def row(ends)
    date = @user.timezone { ends.in_time_zone.strftime("%b %-d") }
    "New #{AppDevice::APPS.dig(@app, :name)} build: TestFlight's ends #{date}"
  end
end
