require "random/secure"

module FUD
  class SavedFile
    getter path : String
    getter size : Int64
    getter mime_type : String

    class TooLargeError < Exception
    end

    private def initialize(@path, @size, @mime_type)
    end

    # The caller owns the source IO; only fully received, accepted files are published.
    def self.from_io(source : IO, *, directory : String, max_size : Int, filename : String = "") : self
      raise ArgumentError.new("Maximum upload size must be positive") if max_size <= 0

      file = File.tempfile(prefix: Random::Secure.hex(16), suffix: nil, dir: File.join(directory, "tmp"))

      begin
        size = IO.copy(source, file, max_size.to_i64 + 1)

        raise TooLargeError.new("File exceeds #{max_size} bytes") if size > max_size

        extension = File.extname(filename).downcase

        file.rewind if extension.empty?

        mime_type = MimeGuess.guess(
          filename,
          io: file,
        )

        # 只有文件名没有扩展名时，才按猜测类型补充扩展名。
        if extension.empty?
          extension = if mime_type == MimeGuess::FALLBACK_MIME_TYPE
                        ".bin"
                      else
                        MimeGuess::MIME_TYPES.key_for(mime_type)
                      end
        end

        name = "#{File.basename(file.path)}#{extension}"
        parent = File.join(directory, "files", name[0].to_s, name[1].to_s, name[2].to_s)
        create_directory(parent)
        path = File.join(parent, name)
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

    # 并行上传可能共用目录；其他线程先创建成功时继续补齐剩余层级。
    private def self.create_directory(path : String) : Nil
      loop do
        begin
          Dir.mkdir_p(path)

          return
        rescue ex : File::AlreadyExistsError
          raise ex unless Dir.exists?(ex.file)
        end
      end
    end
  end
end
