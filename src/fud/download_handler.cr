module FUD
  class DownloadHandler < HTTP::StaticFileHandler
    def initialize(
      directory : String,
      *,
      @url_prefix : String,
      @cache_control : String = DEFAULT_CACHE_CONTROL,
    )
      super(directory, fallthrough: false, directory_listing: false)
    end

    def call(context : HTTP::Server::Context) : Nil
      path = Path.posix(URI.decode(context.request.path)).expand("/").to_s
      return call_next(context) unless path.starts_with?("#{@url_prefix}/")

      context.response.headers["X-Content-Type-Options"] = "nosniff"
      super
    end

    protected def request_path(path : String) : String
      Path.posix(path).expand("/").to_s.lchop(@url_prefix)
    end

    private def serve_file_with_cache(context, file_info, file_path)
      context.response.headers["Cache-Control"] = @cache_control

      # HEAD 只返回响应头；删除 Range，避免标准库进入范围发送分支，
      # 绕过不读取文件主体的 serve_file_full 实现。
      if context.request.method == "HEAD"
        context.request.headers.delete("Range")
      elsif range = context.request.headers["Range"]?
        # 多个范围统一按普通请求处理，避免组装多个文件片段。
        if range.includes?(',')
          context.request.headers.delete("Range")
        elsif validator = context.request.headers["If-Range"]?
          # 示例：从第 1000 字节开始，发送到文件末尾，时间匹配，继续下载，否则重新下载。
          # Range: bytes=1000-
          # If-Range: Tue, 29 Dec 2026 10:00:00 GMT
          # 日期完全匹配才继续范围下载；标准库只生成弱 ETag，不能用于 If-Range。
          date = HTTP.parse_time(validator)

          unless date && file_info.modification_time.to_unix == date.to_unix
            context.request.headers.delete("Range")
          end
        end
      end

      super
    end

    private def serve_file_full(context, file, file_info)
      if context.request.method == "HEAD"
        context.response.status_code = 200
        context.response.content_length = file_info.size
      else
        super
      end
    end
  end
end
