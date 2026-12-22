module ImageServer
  class Upload
    getter path : String
    getter size : Int64
    getter mime_type : String

    class TooLargeError < Exception
    end

    class UnsupportedTypeError < Exception
    end

    private EXTENSIONS = {
      "image/jpeg" => "jpg",
      "image/png"  => "png",
      "image/gif"  => "gif",
      "image/webp" => "webp",
      "image/avif" => "avif",
      "image/bmp"  => "bmp",
      "image/tiff" => "tiff",
    }

    private def initialize(@path, @size, @mime_type)
    end

    # The caller owns the source IO; only fully received, accepted files are published.
    def self.save(source : IO, *, directory : String, max_size : Int) : self
      raise ArgumentError.new("Maximum upload size must be positive") if max_size <= 0

      file = File.tempfile(prefix: "upload", suffix: nil, dir: File.join(directory, "tmp"))
      
      begin
        size = IO.copy(source, file, max_size.to_i64 + 1)
        
        raise TooLargeError.new("Image exceeds #{max_size} bytes") if size > max_size

        file.rewind
        
        mime_type = ImageType.detect(file)
        
        extension = EXTENSIONS[mime_type]? if mime_type
        
        raise UnsupportedTypeError.new("Unsupported image type") unless mime_type && extension

        path = File.join(directory, "files", "#{File.basename(file.path)}.#{extension}")
      ensure
        file.close
      end

      # 硬链接，如果目标存在，会报错。
      File.link(file.path, path)
      File.delete(file.path)
      new(path, size, mime_type)
    rescue ex
      File.delete?(file.path) if file
      raise ex
    end
  end
end
