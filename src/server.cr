require "./fud"

Log.setup_from_env(default_level: :info)
workers = ENV["WORKERS"]?.try(&.to_i) || Fiber::ExecutionContext.default_workers_count

raise ArgumentError.new("WORKERS must be positive") if workers <= 0

# 代码只放在 src/server.cr 独立入口中，没有放进 FUD.server 或 FUD::Server#initialize，
# 因此不会擅自改变引用 FUD 的宿主程序的执行上下文。
Fiber::ExecutionContext.default.resize(workers)

directory = ENV.fetch("STORAGE_DIR", FUD::DEFAULT_STORAGE_DIR)
download_prefix = ENV.fetch("DOWNLOAD_PREFIX", FUD::DEFAULT_DOWNLOAD_PREFIX)
max_upload_size = ENV.fetch("MAX_UPLOAD_SIZE", FUD::DEFAULT_MAX_UPLOAD_SIZE.to_s).to_i64
max_uploads = ENV.fetch("MAX_UPLOADS", FUD::DEFAULT_MAX_UPLOADS.to_s).to_i
upload_timeout = ENV["UPLOAD_TIMEOUT"]?.try(&.to_i.seconds) || FUD::DEFAULT_UPLOAD_TIMEOUT
read_timeout = ENV["READ_TIMEOUT"]?.try(&.to_i.seconds) || FUD::DEFAULT_READ_TIMEOUT
write_timeout = ENV["WRITE_TIMEOUT"]?.try(&.to_i.seconds) || FUD::DEFAULT_WRITE_TIMEOUT
cache_control = ENV.fetch("CACHE_CONTROL", FUD::DEFAULT_CACHE_CONTROL)

server = FUD.server(
  directory,
  download_prefix: download_prefix,
  download_base_url: ENV["DOWNLOAD_BASE_URL"]?,
  max_upload_size: max_upload_size,
  max_uploads: max_uploads,
  upload_timeout: upload_timeout,
  read_timeout: read_timeout,
  write_timeout: write_timeout,
  cache_control: cache_control,
)

address = server.bind_tcp(
  host: ENV.fetch("HOST", "127.0.0.1"),
  port: ENV.fetch("PORT", "8080").to_i
)

# 使用 Podman 时，StopTimeout 必须更长，并为关闭连接和清理留余量；调大此值时同步调整。
shutdown_timeout = ENV.fetch("SHUTDOWN_TIMEOUT", "5").to_i.seconds

raise ArgumentError.new("SHUTDOWN_TIMEOUT must be positive") unless shutdown_timeout > Time::Span.zero

# 第一次 Ctrl+C → 停止监听 → 等待已有连接
# 第二次 Ctrl+C → 跳过 close，继续原来的等待
Signal::INT.trap { server.close unless server.closed? }
Signal::TERM.trap { server.close unless server.closed? }

Log.info { "Serving #{File.expand_path(File.join(directory, "files"))} at http://#{address} workers=#{workers}" }

server.listen

forced_close = !server.wait_for_shutdown(shutdown_timeout)

Log.info { "Stopped forced_close=#{forced_close}" }
