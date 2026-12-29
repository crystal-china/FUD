require "http/formdata"
require "json"

module FUD
  class UploadHandler
    include HTTP::Handler

    def initialize(
      @directory : String,
      *,
      @url_prefix : String,
      @max_size : Int64,
      @max_request_size : Int64,
      @public_base_url : String? = nil,
      max_uploads : Int32 = DEFAULT_MAX_UPLOADS,
      @upload_timeout : Time::Span = DEFAULT_UPLOAD_TIMEOUT,
    )
      raise ArgumentError.new("Maximum upload size must be positive") if @max_size <= 0

      raise ArgumentError.new("Request limit must exceed file limit") if @max_request_size <= @max_size

      raise ArgumentError.new("MAX_UPLOADS must be positive") if max_uploads <= 0

      raise ArgumentError.new("Upload timeout must be positive") if @upload_timeout <= Time::Span.zero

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
          receive_upload(context)
        ensure
          @slots.send(nil)
        end
      else
        context.response.headers["Retry-After"] = "1"
        error(context, 503, "Too many concurrent uploads")
      end
    end

    private def receive_upload(context) : Nil
      # 接收并验证上传。
      saved = receive_file(context)

      return unless saved

      # 成功响应在上传接收的异常捕获范围之外，写入失败不再转换为上传错误。
      relative = Path[saved.path].relative_to(Path[@directory] / "files").to_s

      context.response.status_code = 201
      context.response.content_type = "application/json"
      {url: "#{@public_base_url}#{@url_prefix}/#{URI.encode_path(relative)}", size: saved.size, mime_type: saved.mime_type}.to_json(context.response)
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

        upload = SavedFile.from_io(part.body, directory: @directory, max_size: @max_size)
      rescue ex
        # 阻止标准库 ensure 在上传失败后继续读取请求体，并保留原异常。
        limited_body.abort(ex)

        raise ex

      end

      limited_body.skip_to_end

      saved = upload || raise ArgumentError.new("Missing file field")
      accepted = true

      saved
    rescue ex : SavedFile::TooLargeError

      return error(context, 413, ex.message.to_s)

    rescue ex : SavedFile::UnsupportedTypeError

      return error(context, 415, ex.message.to_s)

    rescue ex : IO::TimeoutError

      return error(context, 408, "Upload timed out")

    rescue ex : ArgumentError | IO::EOFError | HTTP::FormData::Error | MIME::Multipart::Error

      return error(context, 400, "Invalid multipart upload")

    ensure
      File.delete?(upload.path) if upload && !accepted
    end

    private def error(context, status, message) : Nil
      context.response.status_code = status
      context.response.content_type = "application/json"
      context.response.headers["Connection"] = "close"
      {error: message}.to_json(context.response)
    end
  end
end
