require "http/server"
require "./fud/version"
require "./fud/download_handler"
require "./fud/image_type"
require "./fud/saved_file"
require "./fud/limited_body"
require "./fud/upload_handler"
require "./fud/server"

module FUD
  DEFAULT_STORAGE_DIR      = "./data"
  DEFAULT_URL_PREFIX       = "/files"
  DEFAULT_MAX_UPLOAD_SIZE  = 5_i64 * 1024 * 1024
  DEFAULT_REQUEST_OVERHEAD = 128_i64 * 1024
  DEFAULT_MAX_UPLOADS      = 16
  DEFAULT_UPLOAD_TIMEOUT   = 60.seconds
  DEFAULT_READ_TIMEOUT     = 30.seconds
  DEFAULT_WRITE_TIMEOUT    = 30.seconds
  DEFAULT_CACHE_CONTROL    = "public, max-age=0, must-revalidate"

  def self.server(
    directory : String,
    *,
    url_prefix : String = DEFAULT_URL_PREFIX,
    public_base_url : String? = nil,
    max_upload_size : Int64 = DEFAULT_MAX_UPLOAD_SIZE,
    max_uploads : Int32 = DEFAULT_MAX_UPLOADS,
    upload_timeout : Time::Span = DEFAULT_UPLOAD_TIMEOUT,
    read_timeout : Time::Span = DEFAULT_READ_TIMEOUT,
    write_timeout : Time::Span = DEFAULT_WRITE_TIMEOUT,
    cache_control : String = DEFAULT_CACHE_CONTROL,
  ) : Server
    unless Dir.exists?(directory)
      raise ArgumentError.new("Storage directory does not exist: #{directory}")
    end

    prefix = url_prefix.strip.strip('/')
    url_prefix = Path.posix(prefix.empty? ? DEFAULT_URL_PREFIX : "/#{prefix}").expand("/").to_s
    public_base_url = public_base_url.try(&.strip.rstrip('/'))

    if url_prefix == "/"
      raise ArgumentError.new("URL prefix must not resolve to root")
    end

    {"files", "tmp"}.each do |name|
      Dir.mkdir_p(File.join(directory, name))
    end

    handlers = [] of HTTP::Handler
    handlers << UploadHandler.new(
      directory,
      public_base_url: public_base_url,
      url_prefix: url_prefix,
      max_size: max_upload_size,
      max_uploads: max_uploads,
      upload_timeout: upload_timeout,
    )

    handlers << DownloadHandler.new(
      File.join(directory, "files"),
      url_prefix: url_prefix,
      cache_control: cache_control
    )

    Server.new(
      handlers,
      read_timeout: read_timeout,
      write_timeout: write_timeout
    )
  end
end
