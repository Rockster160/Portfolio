# Finds pages and folders at any depth, by name first and then by what a page says.
#
# The folder list only shows one level, so a page three folders down was
# unreachable from a search at the top. `within:` keeps a search inside a folder
# to that folder and everything under it. Each hit carries the folders it sits
# in, which is what tells two pages of the same name apart.
class PageSearch
  LIMIT = 40

  def self.call(user, query, within: nil)
    new(user, query, within: within).call
  end

  def initialize(user, query, within: nil)
    @user = user
    @query = query.to_s.squish
    @within = within
  end

  def call
    return [] if @query.blank?

    (folder_hits + page_hits).sort_by { |hit| hit.delete(:rank) }.first(LIMIT)
  end

  private

  def folder_hits
    scope = @user.folders.where("folders.name ILIKE :like", like: like)
    scope = scope.where(id: inside_ids - [@within.id]) if @within
    scope.map { |folder|
      hit(:folder, folder, Rails.application.routes.url_helpers.folder_path(folder))
    }
  end

  def page_hits
    scope = @user.pages.where("pages.name ILIKE :like OR pages.content ILIKE :like", like: like)
    scope = scope.where(folder_id: inside_ids) if @within
    scope.map { |page|
      named = page.name.to_s.downcase.include?(needle)
      found = hit(:page, page, Rails.application.routes.url_helpers.page_path(page), named: named)
      found.merge(snippet: (snippet_of(page.content) unless named))
    }
  end

  # A name match outranks a content match; within each, the whole name, then a
  # prefix, then the start of a word, shorter names first.
  def hit(type, record, url, named: true)
    name = record.name.to_s
    {
      type: type,
      id:   record.id,
      name: name,
      url:  url,
      path: path_to(record.folder_id),
      rank: [named ? rank_of(name.downcase) : 4, name.length, name.downcase],
    }
  end

  def rank_of(name)
    return 0 if name == needle
    return 1 if name.start_with?(needle)
    return 2 if name.include?(" #{needle}")

    3
  end

  # The line the match is on, trimmed to the words around it.
  def snippet_of(content)
    line = content.to_s.lines.find { |text| text.downcase.include?(needle) }.to_s.squish
    at = line.downcase.index(needle).to_i
    start = [at - 40, 0].max
    text = line[start, 120].to_s
    "#{"…" if start.positive?}#{text}#{"…" if start + 120 < line.length}"
  end

  def path_to(folder_id)
    names = []
    while folder_id && (folder = folders[folder_id])
      names.unshift(folder.name)
      folder_id = folder.folder_id
    end
    names.join(" / ")
  end

  def inside_ids
    @inside_ids ||= descendant_ids
  end

  # The folder searched in and every folder under it, however deep.
  def descendant_ids
    ids = [@within.id]
    frontier = ids
    while frontier.any?
      frontier = folders.values.select { |folder| frontier.include?(folder.folder_id) }.map(&:id)
      frontier -= ids
      ids += frontier
    end
    ids
  end

  def folders
    @folders ||= @user.folders.index_by(&:id)
  end

  def needle
    @needle ||= @query.downcase
  end

  def like
    "%#{@query.gsub(/[\\%_]/) { |char| "\\#{char}" }}%"
  end
end
