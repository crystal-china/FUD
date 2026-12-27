require "./fud"

Log.setup_from_env(default_level: :info)
workers = ENV["WORKERS"]?.try(&.to_i) || Fiber::ExecutionContext.default_workers_count
raise ArgumentError.new("WORKERS must be positive") unless workers > 0
Fiber::ExecutionContext.default.resize(workers)

directory = ENV.fetch("STORAGE_DIR", "./data")
url_prefix = ENV.fetch("URL_PREFIX", "/files").rstrip('/')
host = ENV.fetch("HOST", "127.0.0.1")
port = ENV.fetch("PORT", "8080").to_i
max_upload_size = ENV.fetch("MAX_UPLOAD_SIZE", "5242880").to_i64

server = FUD.server(
  directory,
  url_prefix: url_prefix,
  public_base_url: ENV["PUBLIC_BASE_URL"]?,
  max_upload_size: max_upload_size,
  max_request_size: ENV.fetch("MAX_REQUEST_SIZE", (max_upload_size + 128 * 1024).to_s).to_i64,
  max_uploads: ENV.fetch("MAX_UPLOADS", "4").to_i,
  upload_timeout: ENV.fetch("UPLOAD_TIMEOUT", "60").to_i.seconds,
  read_timeout: ENV.fetch("READ_TIMEOUT", "30").to_i.seconds,
  write_timeout: ENV.fetch("WRITE_TIMEOUT", "30").to_i.seconds,
  cache_control: ENV.fetch("CACHE_CONTROL", "public, max-age=0, must-revalidate"),
)
address = server.bind_tcp(host, port)

shutdown_timeout = ENV.fetch("SHUTDOWN_TIMEOUT", "10").to_i.seconds
raise ArgumentError.new("SHUTDOWN_TIMEOUT must be positive") unless shutdown_timeout > Time::Span.zero

Signal::INT.trap { server.close unless server.closed? }
Signal::TERM.trap { server.close unless server.closed? }

Log.info { "Serving #{File.expand_path(File.join(directory, "files"))} at http://#{address}#{URI.encode_path(url_prefix)}/ workers=#{workers} upload=#{ENV.has_key?("PUBLIC_BASE_URL")}" }
server.listen
drained = server.wait_for_shutdown(shutdown_timeout)
Log.info { "Stopped drained=#{drained}" }
