# The app installs a change is waiting on, one item each on the Claude list: "Install Familiar on
# Mac". Whoever changes an app names the devices the change reaches (`bin/ios <app> needs mac`),
# so a change to how the Mac or the watch behaves waits only on that device. An item comes off once
# its device opens a build made after the change.
class AppDevices::Installs
  LIST = "Claude".freeze
  # The kinds of device each app is installed on from Xcode, by what they're called on the list.
  # The watch runs the Familiar watch app, which can be installed on its own.
  DEVICES = {
    familiar: { iphone: "iPhone", ipad: "iPad", mac: "Mac", watch: "Watch" },
    lists:    { iphone: "iPhone", ipad: "iPad" },
    calendar: { iphone: "iPhone", ipad: "iPad" },
  }.freeze
  # The kind of device each platform a device signs in with is.
  PLATFORM_DEVICES = { ios: :iphone, ipados: :ipad, macos: :mac }.freeze

  def self.needed!(user, app:, devices:) = new(user).needed!(app, devices)

  def self.built!(user, app:, device:, built_at:) = new(user).built!(app, device, built_at)

  def self.device_for(app_device) = PLATFORM_DEVICES[app_device.platform.to_s.to_sym]

  # Read afresh: what's kept here changes from other requests, and a caller's copy of the user (a
  # memoized `User.me`) can be from before them.
  def initialize(user)
    @user = User.find(user.id)
  end

  # `all` is every device the app is on: the kinds signed in to it, and the Familiar watch app.
  # Returns the names of every install waiting.
  def needed!(app, devices)
    app = AppDevice.app_named(app)
    kinds = Array(devices).flat_map { |device| device.to_s.downcase.split(/[\s,]+/) }.compact_blank
    kinds = kinds.flat_map { |kind| kind == "all" ? everywhere(app) : [kind] }.uniq
    raise ArgumentError, "Name the devices the change reaches" if kinds.empty?

    unknown = kinds - DEVICES[app].keys.map(&:to_s)
    raise ArgumentError, "#{app_name(app)} isn't installed on #{unknown.join(", ")}" if unknown.any?

    since = Time.current.iso8601
    kept = waiting.reject { |entry| entry["app"] == app.to_s && kinds.include?(entry["device"]) }
    added = kinds.map { |kind| { "app" => app.to_s, "device" => kind, "since" => since } }
    save(kept + added)
    kinds.each { |kind| list&.ensure_item(item_name(app, kind)) }
    waiting.map { |entry| item_name(entry["app"], entry["device"]) }
  end

  # A device opening a build: whatever it was waiting on from before that build is done.
  def built!(app, device, built_at)
    built_at = Time.zone.parse(built_at.to_s) unless built_at.respond_to?(:utc)
    return if built_at.nil? || device.nil?

    done, kept = waiting.partition { |entry|
      entry["app"] == app.to_s && entry["device"] == device.to_s &&
        built_at >= Time.zone.parse(entry["since"].to_s)
    }
    return if done.empty?

    save(kept)
    list&.remove(item_name(app, device))
  end

  private

  def waiting = Array(@user.app_installs)

  def save(entries)
    @user.update!(app_installs: entries)
  end

  def list
    @list ||= @user.list_by_name(LIST)
  end

  def everywhere(app)
    signed_in = @user.app_devices.active.where(app: app).map { |device| self.class.device_for(device) }
    signed_in << :watch if app == :familiar
    signed_in.compact.map(&:to_s)
  end

  def app_name(app) = AppDevice::APPS.dig(app.to_sym, :name)

  def item_name(app, device)
    "Install #{app_name(app)} on #{DEVICES.dig(app.to_sym, device.to_sym)}"
  end
end
