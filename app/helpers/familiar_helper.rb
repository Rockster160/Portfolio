module FamiliarHelper
  # Every pet's identity, resolved through the asset pipeline, for the client to
  # repaint from on a conversation switch.
  #
  # Rendered once as a blob rather than riding each conversation's wire payload,
  # because the client needs themes it has no open thread for: the drawer shows
  # a pet per row, and switching into a thread warms that pet's face images. It
  # stays generated from Familiar::Themes, so adding a companion is still one entry
  # there and nothing to remember here.
  # "15 min", "1 hr", "2 hrs" — a hearth setting's length, as its picker shows it.
  def hearth_minutes_label(minutes)
    return "#{minutes} min" if minutes < 60

    hours = minutes / 60
    "#{hours} #{"hr".pluralize(hours)}"
  end

  # 0-23 as the clock reads it: "12 AM", "9 PM".
  def hearth_hour_label(hour)
    "#{((hour - 1) % 12) + 1} #{hour < 12 ? "AM" : "PM"}"
  end

  def familiar_themes_json
    Familiar::Themes.all.to_h { |theme, chrome|
      [theme, {
        name:       chrome[:name],
        color:      chrome[:color],
        avatar:     asset_path(chrome[:avatar]),
        touch_icon: asset_path(chrome[:touch_icon]),
        favicon:    asset_path(chrome[:favicon]),
        faces:      familiar_face_paths(theme),
        aliases:    familiar_face_aliases(theme),
        alarm_face: Familiar::Companion.find(theme).alarm_face,
      }]
    }.to_json
  end

  # A pet's face set as `{ expression => fingerprinted_url }`, read straight off
  # disk. The hero paints the character from this (familiar/hero.js sets the one
  # for the current expression as the face layer's background), and switching
  # into a thread warms the lot before the hero asks for any. Keyed by
  # expression so neither the client nor the stylesheet keeps a second list of
  # which faces a pet has — the folder is the only source, which is what lets a
  # companion be its images plus its sentiment map and nothing else.
  def familiar_face_paths(theme)
    faces = Rails.root.glob("app/assets/images/familiar/#{theme}/face_*.{png,svg}").sort.to_h { |path|
      [File.basename(path, ".*").delete_prefix("face_"), image_path("familiar/#{theme}/#{File.basename(path)}")]
    }
    faces
  end

  # `{ expression => face it has art for }` for every expression name this pet
  # was never drawn with - `pounce`, `thinking`, another pet's mood - pointing at
  # its nearest drawing on the mood axes (Familiar::Faces.resolve). Sent beside the
  # art rather than as more URLs, so the page carries each image once.
  def familiar_face_aliases(theme)
    Familiar::Faces.resolved_names(theme).filter_map { |name, drawn|
      [name.to_s, drawn.to_s] if name != drawn
    }.to_h
  end

  # The URL for one expression: its own art, else the nearest drawing this pet
  # has (Familiar::Faces.resolve), else neutral for a name no pet has ever had.
  # Used for the hero's first paint, before the client takes over.
  def familiar_face_url(theme, expression)
    faces = familiar_face_paths(theme)
    faces[expression.to_s] || faces[Familiar::Faces.resolve(theme, expression).to_s] || faces["neutral"]
  end

  # Compact form of an absolute filesystem path — swaps `/Users/zoro`
  # (or whatever the current runtime user's home is) for `~`. Used by the
  # pwd bar so the drawer / header stays tight even for deep paths.
  def short_home(path)
    return "" if path.blank?

    home = ENV["HOME"].to_s
    return path if home.empty?
    path.start_with?(home) ? path.sub(home, "~") : path
  end
end
