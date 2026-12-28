module FUD
  # Bounds all multipart bytes, including headers, preamble and discarded parts.
  class LimitedBody < IO
    def initialize(@source : IO, @remaining : Int64)
    end

    def read(slice : Bytes) : Int32
      raise SavedFile::TooLargeError.new("Upload request is too large") if @remaining < 0
      return 0 if slice.empty?

      count = @source.read(slice[0, Math.min(slice.size.to_i64, @remaining + 1).to_i])
      @remaining -= count
      raise SavedFile::TooLargeError.new("Upload request is too large") if @remaining < 0
      count
    end

    def peek : Bytes?
      raise SavedFile::TooLargeError.new("Upload request is too large") if @remaining < 0
      bytes = @source.peek || return nil
      bytes[0, Math.min(bytes.size.to_i64, @remaining + 1).to_i]
    end

    def skip(bytes_count : Int) : Nil
      raise SavedFile::TooLargeError.new("Upload request is too large") if @remaining < 0
      return if bytes_count <= 0

      count = Math.min(bytes_count.to_i64, @remaining + 1)
      @source.skip(count)
      @remaining -= count
      raise SavedFile::TooLargeError.new("Upload request is too large") if @remaining < 0
    end

    def write(slice : Bytes) : NoReturn
      raise IO::Error.new("Read-only request body")
    end
  end
end
