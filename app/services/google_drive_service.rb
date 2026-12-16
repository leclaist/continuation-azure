require "google/apis/drive_v3"
require "googleauth"
require "nokogiri"

class GoogleDriveService
  FOLDER_ID = ENV["GOOGLE_DRIVE_FOLDER_ID"]
  SCOPE = Google::Apis::DriveV3::AUTH_DRIVE_READONLY
  AUDIO_MIME_TYPES = %w[audio/mpeg audio/mp4 audio/x-m4a].freeze

  # How long until an edit, a new entry, or a new recording in Drive shows up
  # on the site. Each refresh is one cheap folder listing — it doesn't
  # re-download anything that hasn't changed (see content_key).
  REFRESH_INTERVAL = 5.minutes

  # Content is cached under each doc's Drive modifiedTime, so it's re-exported
  # only when the doc actually changes. This TTL just stops superseded
  # versions lingering in the cache forever.
  CONTENT_TTL = 1.week

  def initialize
    @drive = Google::Apis::DriveV3::DriveService.new
    @drive.authorization = Google::Auth::ServiceAccountCredentials.make_creds(
      json_key_io: StringIO.new(ENV["GOOGLE_SERVICE_ACCOUNT_JSON"]),
      scope: SCOPE
    )
  end

  # { 2008 => [Entry, ...], 2009 => [...] }
  # Key is versioned because Entry gained modified_time — a Marshal'd struct
  # with the old members can't be loaded back into the new one.
  def files_by_year
    Rails.cache.fetch("drive/files_by_year/v2", expires_in: REFRESH_INTERVAL) do
      list_files
        .filter_map { |f| build_entry(f) }
        .group_by(&:year)
    end
  end

  def files_for_year(year)
    (files_by_year[year.to_i] || []).sort_by(&:date)
  end

  def file_by_slug(year, slug)
    files_for_year(year).find { |e| e.slug == slug }
  end

  # Returns just the <body> HTML of the exported doc. `fresh: true` bypasses
  # (and refreshes) the cache — used by the nightly live check.
  def content_html(entry, fresh: false)
    Rails.cache.fetch(content_key(entry, "file"), expires_in: CONTENT_TTL, force: fresh) do
      io = StringIO.new
      @drive.export_file(entry.id, "text/html", download_dest: io)
      extract_body(io.string)
    end
  end

  # { "mar-12-2026" => AudioFile(id:, mime_type:, size:), ... }
  # Key is versioned because AudioFile's members changed — a Marshal'd struct
  # with the old members can't be loaded back into the new one.
  def audio_by_slug
    Rails.cache.fetch("drive/audio_by_slug/v2", expires_in: REFRESH_INTERVAL) do
      list_audio_files
        .index_by { |f| File.basename(f.name, ".*").downcase }
        .transform_values { |f| build_audio_file(f) }
    end
  end

  def audio_for(slug)
    audio_by_slug[slug.downcase]
  end

  # Streams a Drive file's bytes to the given block as they arrive over the
  # wire, rather than buffering the whole file in memory. `range` (an inclusive
  # Integer Range) asks Drive for just those bytes.
  def stream_audio(file_id, range: nil, &block)
    options = range && { header: { "Range" => "bytes=#{range.first}-#{range.last}" } }
    @drive.get_file(file_id, download_dest: ChunkWriter.new(&block), options: options)
  end

  # Summed from per-entry counts that are cached like the content, so after an
  # edit only the changed entries are re-exported and re-counted.
  def total_word_count
    files_by_year.values.flatten.sum { |entry| word_count(entry) }
  end

  def word_count(entry)
    Rails.cache.fetch(content_key(entry, "words"), expires_in: CONTENT_TTL) do
      Nokogiri::HTML(content_html(entry)).text.scan(/\S+/).size
    end
  end

  def self.parse_date(name)
    Date.parse(name)
  rescue ArgumentError, TypeError
    nil
  end

  def self.to_slug(date)
    date.strftime("%b-%d-%Y").downcase
  end

  private

  Entry = Struct.new(:id, :name, :date, :year, :slug, :modified_time, keyword_init: true)
  AudioFile = Struct.new(:id, :mime_type, :size, keyword_init: true)

  class ChunkWriter
    def initialize(&block)
      @block = block
    end

    def write(chunk)
      @block.call(chunk)
    end
  end

  def build_entry(file)
    date = self.class.parse_date(file.name)
    return nil unless date

    Entry.new(
      id: file.id,
      name: file.name,
      date: date,
      year: date.year,
      slug: self.class.to_slug(date),
      modified_time: file.respond_to?(:modified_time) ? file.modified_time : nil
    )
  end

  # Drive bumps modifiedTime on every edit, so a new key means new content.
  def content_key(entry, kind)
    "drive/#{kind}/#{entry.id}/#{entry.modified_time&.iso8601}"
  end

  def list_files
    result = @drive.list_files(
      q: "'#{FOLDER_ID}' in parents and trashed = false and mimeType = 'application/vnd.google-apps.document'",
      fields: "files(id, name, modifiedTime)",
      page_size: 1000
    )
    result.files || []
  end

  def build_audio_file(file)
    AudioFile.new(id: file.id, mime_type: file.mime_type, size: file.size&.to_i)
  end

  def list_audio_files
    mime_clause = AUDIO_MIME_TYPES.map { |type| "mimeType = '#{type}'" }.join(" or ")
    result = @drive.list_files(
      q: "'#{FOLDER_ID}' in parents and trashed = false and (#{mime_clause})",
      fields: "files(id, name, mimeType, size)",
      page_size: 1000
    )
    result.files || []
  end

  def extract_body(html)
    Nokogiri::HTML(html).at("body")&.inner_html || html
  end
end
