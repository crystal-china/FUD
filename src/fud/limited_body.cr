module FUD
  # Bounds bytes consumed from the multipart request body,
  # including headers, boundaries, preamble and epilogue.
  class LimitedBody < IO
    @error : Exception?
    @buffered_bytes = 0_i64
    @deadline_check_counter = 0_u32

    def initialize(@source : IO, @remaining : Int64, *, timeout : Time::Span = DEFAULT_UPLOAD_TIMEOUT)
      @deadline = Time.instant + timeout
      @buffered_body = @source.is_a?(HTTP::FixedLengthContent) || @source.is_a?(HTTP::ChunkedContent)
    end

    def abort(error : Exception) : Nil
      @error ||= error
    end

    def read(slice : Bytes) : Int32
      check_readable!

      return 0 if slice.empty?

      limit = Math.min(
        slice.size.to_i64,
        @remaining + 1,
      )
      count = @source.read(slice[0, limit.to_i])
      @remaining -= count
      @buffered_bytes = 0_i64

      check_readable!

      count
    end

    def peek : Bytes?
      force_check = !@buffered_body || @buffered_bytes == 0

      check_readable!(force_check)

      bytes = @source.peek

      check_readable!(force_check)

      @buffered_bytes = bytes.try(&.size.to_i64) || 0_i64

      return nil unless bytes

      limit = Math.min(
        bytes.size.to_i64,
        @remaining + 1,
      )

      bytes[0, limit.to_i]
    end

    def skip(bytes_count : Int) : Nil
      force_check = !@buffered_body || bytes_count > @buffered_bytes

      check_readable!(force_check)

      raise ArgumentError.new("Negative skip count") if bytes_count < 0

      return if bytes_count == 0

      count = Math.min(
        bytes_count.to_i64,
        @remaining + 1,
      )
      @source.skip(count)
      @remaining -= count
      @buffered_bytes = Math.max(
        0_i64,
        @buffered_bytes - count,
      )

      check_readable!(force_check)
    end

    # 接受上传前强制检查，不能因未达到采样次数而放过已超时的请求。
    def finish! : Nil
      check_readable!
    end

    def write(slice : Bytes) : NoReturn
      raise IO::Error.new("Read-only request body")
    end

    @[AlwaysInline]
    private def check_readable!(force_deadline : Bool = true) : Nil
      if error = @error
        raise error
      end

      raise SavedFile::TooLargeError.new("Upload request is too large") if @remaining < 0

      @deadline_check_counter &+= 1

      # 潜在阻塞操作逐次检查；标准请求体的独占缓冲路径每 256 个检查点采样。
      if force_deadline || (@deadline_check_counter & 0xff) == 0
        raise IO::TimeoutError.new("Upload deadline exceeded") if Time.instant >= @deadline
      end
    end
  end
end
