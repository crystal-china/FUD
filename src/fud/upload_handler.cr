require "http/formdata"
require "json"
require "log"

module FUD
  class UploadHandler
    include HTTP::Handler
    Log = ::Log.for("fud.upload")

    def initialize(
      @directory : String,
      *,
      @download_prefix : String,
      @max_size : Int64,
      @download_base_url : String? = nil,
      max_uploads : Int32 = DEFAULT_MAX_UPLOADS,
      @upload_timeout : Time::Span = DEFAULT_UPLOAD_TIMEOUT,
    )
      raise ArgumentError.new("Maximum upload size must be positive") if @max_size <= 0

      raise ArgumentError.new("MAX_UPLOADS must be positive") if max_uploads <= 0

      raise ArgumentError.new("Upload timeout must be positive") if @upload_timeout <= Time::Span.zero

      @max_request_size = @max_size + DEFAULT_REQUEST_OVERHEAD
      @slots = Channel(Nil).new(max_uploads)

      max_uploads.times { @slots.send(nil) }
    end

    def call(context : HTTP::Server::Context) : Nil
      return call_next(context) unless context.request.path == "/upload"

      if context.request.method != "POST"
        context.response.headers["Allow"] = "POST"
        return error(context, 405, "Method not allowed")
      end

      select
      when @slots.receive
        begin
          # 接收并验证上传。
          saved = receive_file(context)

          return unless saved

          relative = Path[saved.path].relative_to(Path[@directory] / "files").to_s

          Log.info { "saved #{relative} size=#{(saved.size / 1024.0).round(1)}K type=#{saved.mime_type}" }
          context.response.status_code = 201
          context.response.content_type = "application/json"
          {url: "#{@download_base_url}#{@download_prefix}/#{URI.encode_path(relative)}", size: saved.size, mime_type: saved.mime_type}.to_json(context.response)
        ensure
          @slots.send(nil)
        end
      else
        context.response.headers["Retry-After"] = "1"
        error(context, 503, "Too many concurrent uploads")
      end
    end

    private def receive_file(context) : SavedFile?
      upload = nil.as(SavedFile?)
      accepted = false

      if (length = context.request.content_length) && length > @max_request_size
        return error(context, 413, "Upload request is too large")
      end

      body = context.request.body || raise ArgumentError.new("Missing request body")

      limited_body = LimitedBody.new(body, @max_request_size, timeout: @upload_timeout)
      context.request.body = limited_body

      HTTP::FormData.parse(context.request) do |part|
        raise ArgumentError.new("Expected one file field") unless part.name == "file" && part.filename && upload.nil?

        upload = SavedFile.from_io(
          part.body,
          directory: @directory,
          max_size: @max_size,
          filename: part.filename.not_nil!,
        )
      rescue ex
        # 阻止标准库 ensure 在上传失败后继续读取请求体，并保留原异常。
        limited_body.abort(ex)

        raise ex
      end

      limited_body.skip_to_end

      # multipart 已结束，不代表客户端发满了声明的 HTTP 请求体。
      if body.is_a?(HTTP::FixedLengthContent) && body.read_remaining > 0
        raise IO::EOFError.new("Incomplete request body")
      end

      limited_body.finish!

      saved = upload || raise ArgumentError.new("Missing file field")
      accepted = true

      saved
    rescue ex : SavedFile::TooLargeError
      error(context, 413, ex.message.to_s)
    rescue ex : IO::TimeoutError
      # deadline 到期 或 底层网络读取等待超时
      error(context, 408, "Upload timed out")
    rescue ex : ArgumentError | IO::EOFError | HTTP::FormData::Error | MIME::Multipart::Error
      error(context, 400, "Invalid multipart upload")
    rescue ex : File::Error
      message = "Upload storage failed"

      Log.error(exception: ex) { message }
      error(context, 500, message)
    rescue ex : IO::Error
      Log.debug(exception: ex) { "Upload I/O failure" }

      raise ex
    ensure
      File.delete?(upload.path) if upload && !accepted
    end

    private def error(context, status, message) : Nil
      Log.debug { "upload status=#{status} #{message}" }
      context.response.status_code = status
      context.response.content_type = "application/json"
      context.response.headers["Connection"] = "close"
      {error: message}.to_json(context.response)
    end
  end
end
