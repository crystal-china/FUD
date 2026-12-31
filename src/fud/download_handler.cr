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
      set_content_type(context)
      context.response.status_code = 200
      context.response.content_length = file_info.size

      return if context.request.method == "HEAD"

      copy_file(
        context,
        file,
        file_info.size,
      )
    end

    private def serve_file_range(context, file, range_header, file_info)
      set_content_type(context)

      header = range_header.lchop?("bytes=")
      ranges = header.try do |value|
        parse_ranges(
          value,
          file_info.size,
        )
      end

      # 范围仍由标准库解析；有效的单范围也按声明长度发送和校验。
      if ranges && ranges.size == 1 && (range = ranges.first).begin < file_info.size
        finish = Math.min(
          range.end,
          file_info.size - 1,
        )
        size = finish - range.begin + 1
        context.response.status_code = 206
        context.response.content_length = size
        context.response.headers["Content-Range"] = "bytes #{range.begin}-#{finish}/#{file_info.size}"

        file.seek(range.begin)
        copy_file(
          context,
          file,
          size,
        )
      else
        super
      end
    end

    # 标准库会先按系统数据库设置类型；发送正文前改用 mime_guess 的映射。
    private def set_content_type(context) : Nil
      context.response.content_type = MimeGuess.from_filename?(URI.decode(context.request.path)) || MimeGuess::FALLBACK_MIME_TYPE
    end

    private def copy_file(context, file, size)
      copied = IO.copy(
        file,
        context.response,
        size,
      )

      # 文件提前结束时终止连接，避免下一个响应混入尚未发完的文件。
      if copied < size
        # 普通 EOF 异常让标准库退出请求循环；ClientError 仍可能继续复用连接。
        raise IO::EOFError.new("Download file ended before the declared length")
      end
    end
  end
end
