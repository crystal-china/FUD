module FUD
  class DownloadHandler < HTTP::StaticFileHandler
    def initialize(directory : String, *, url_prefix : String, @cache_control : String = "public, max-age=0, must-revalidate")
      @url_prefix = url_prefix.rstrip('/')
      super(directory, fallthrough: false, directory_listing: false)
    end

    def call(context : HTTP::Server::Context) : Nil
      path = Path.posix(URI.decode(context.request.path)).expand("/").to_s
      return call_next(context) unless path.starts_with?("#{@url_prefix}/")

      context.response.headers["X-Content-Type-Options"] = "nosniff"
      context.response.headers["Content-Security-Policy"] = "sandbox; default-src 'none'"
      super
    end

    protected def request_path(path : String) : String
      Path.posix(path).expand("/").to_s.lchop(@url_prefix)
    end

    private def serve_file_with_cache(context, file_info, file_path)
      context.response.headers["Cache-Control"] = @cache_control
      if context.request.method == "HEAD"
        context.request.headers.delete("Range")
      elsif context.request.headers.has_key?("Range")
        if validator = context.request.headers["If-Range"]?
          # The standard library emits a weak ETag, which cannot validate If-Range.
          date = HTTP.parse_time(validator)
          unless date && file_info.modification_time.to_unix <= date.to_unix
            context.request.headers.delete("Range")
          end
        end
        if (range = context.request.headers["Range"]?) && range.count(',') >= 8
          context.response.headers["Content-Range"] = "bytes */#{file_info.size}"
          context.response.status_code = 416
          return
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

    private def parse_ranges(header, file_size)
      ranges = super
      return ranges if ranges

      # The standard parser treats an open range beyond EOF as malformed.
      # Preserve its parser, but let the sender return the required 416.
      start, _, finish = header.partition('-')
      if finish.empty? && (offset = start.to_i64?) && offset >= file_size
        [offset..offset]
      end
    end
  end
end
