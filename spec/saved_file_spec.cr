require "./spec_helper"
require "file_utils"

private class UploadSource < IO
  getter read_count = 0
  getter largest_read = 0

  def initialize(@io : IO, @fail_after : Int32? = nil)
  end

  def read(slice : Bytes) : Int32
    @read_count += 1
    if (fail_after = @fail_after) && read_count > fail_after
      raise IO::Error.new("Interrupted upload")
    end

    @largest_read = Math.max(largest_read, slice.size)
    @io.read(slice[0, Math.min(slice.size, 4093)])
  end

  def write(slice : Bytes) : NoReturn
    raise IO::Error.new("Read-only source")
  end
end

private PNG_HEADER = "\x89PNG\r\n\x1a\n\x00\x00\x00\x0d"

describe FUD::SavedFile do
  it "accepts a 64-byte extension" do
    with_upload_directory do |directory|
      extension = ".#{"a" * 63}"
      upload = FUD::SavedFile.from_io(
        IO::Memory.new("content"),
        directory: directory,
        max_size: 1024,
        filename: "file#{extension}",
      )

      File.extname(upload.path).should eq(extension)
      File.read(upload.path).should eq("content")
      Dir.children(File.join(directory, "tmp")).should be_empty
    end
  end

  it "uses the shard's compound suffixes without keeping ordinary dotted basenames" do
    with_upload_directory do |directory|
      filenames = {
        "archive.tar.gz"       => ".tar.gz",
        "archive.TAR.GZ"       => ".tar.gz",
        "archive.tar.bz2"      => ".tar.bz2",
        "archive.tar.xz"       => ".tar.xz",
        "archive.tar.zst"      => ".tar.zst",
        "archive.tar.myformat" => ".myformat",
        "archive.pdf.zip"      => ".pdf.zip",
        "archive.tar"          => ".tar",
        "report.final.pdf"     => ".pdf",
        "folder.tar/report.gz" => ".gz",
      }

      filenames.each do |filename, suffix|
        upload = FUD::SavedFile.from_io(
          IO::Memory.new("unchanged content"),
          directory: directory,
          max_size: 1024,
          filename: filename,
        )

        File.basename(upload.path).split('.', 2).last.should eq(suffix.lchop('.'))
        upload.mime_type.should eq(MimeGuess.from_filename?(filename) || MimeGuess::FALLBACK_MIME_TYPE)
        File.read(upload.path).should eq("unchanged content")
      end
    end
  end

  it "keeps an unknown extension without using the file contents to replace it" do
    with_upload_directory do |directory|
      upload = FUD::SavedFile.from_io(
        IO::Memory.new(PNG_HEADER),
        directory: directory,
        max_size: 1024,
        filename: "picture.myformat",
      )

      File.extname(upload.path).should eq(".myformat")
      upload.mime_type.should eq("application/octet-stream")
      File.read(upload.path).should eq(PNG_HEADER)
    end
  end

  it "adds an extension for a detected nameless upload so its download type can be recovered" do
    with_upload_directory do |directory|
      upload = FUD::SavedFile.from_io(
        IO::Memory.new(PNG_HEADER),
        directory: directory,
        max_size: 1024,
        filename: "picture",
      )

      File.extname(upload.path).should eq(".png")
      upload.mime_type.should eq("image/png")
      File.read(upload.path).should eq(PNG_HEADER)
    end
  end

  it "streams a non-seekable source and returns a saved file without losing its header" do
    with_upload_directory do |directory|
      content = PNG_HEADER + "x" * (128 * 1024)
      input = IO::Memory.new("skip" + content)
      input.skip(4)
      source = UploadSource.new(input)

      upload = FUD::SavedFile.from_io(
        source,
        directory: directory,
        max_size: 256 * 1024,
        filename: "photo.PNG",
      )

      name = File.basename(upload.path)
      File.dirname(upload.path).should eq(File.join(directory, "files", name[0].to_s, name[1].to_s, name[2].to_s))
      File.extname(upload.path).should eq(".png")
      upload.size.should eq(content.bytesize)
      upload.mime_type.should eq("image/png")
      File.read(upload.path).should eq(content)
      source.read_count.should be > 1
      source.largest_read.should be <= IO::DEFAULT_BUFFER_SIZE
      input.closed?.should be_false
      Dir.children(File.join(directory, "tmp")).should be_empty
    end
  end

  it "uses filename mappings without checking file contents" do
    with_upload_directory do |directory|
      content = "arbitrary file content"

      {".png", ".svg", ".pdf", ".zip", ".docx", ".mp4", ".avif", ".txt", ".gz", ".zst"}.each do |extension|
        mime_type = MimeGuess::MIME_TYPES[extension]
        upload = FUD::SavedFile.from_io(
          IO::Memory.new(content),
          directory: directory,
          max_size: 1024,
          filename: "original#{extension}",
        )

        File.extname(upload.path).should eq(extension)
        upload.mime_type.should eq(mime_type)
        File.read(upload.path).should eq(content)
      end
      Dir.children(File.join(directory, "tmp")).should be_empty
    end
  end

  it "accepts the size boundary and rejects excess actual bytes without publishing" do
    with_upload_directory do |directory|
      FUD::SavedFile.from_io(IO::Memory.new(PNG_HEADER), directory: directory, max_size: PNG_HEADER.bytesize)
      source = IO::Memory.new(PNG_HEADER + "x" * 1024)

      expect_raises(FUD::SavedFile::TooLargeError) do
        FUD::SavedFile.from_io(source, directory: directory, max_size: PNG_HEADER.bytesize)
      end

      source.pos.should eq(PNG_HEADER.bytesize + 1)
      source.closed?.should be_false
      Dir.children(File.join(directory, "files")).size.should eq(1)
      Dir.children(File.join(directory, "tmp")).should be_empty
    end
  end

  it "removes partial files after read failures and accepts arbitrary content" do
    with_upload_directory do |directory|
      source = UploadSource.new(IO::Memory.new("x" * 8192), fail_after: 1)
      expect_raises(IO::Error, "Interrupted upload") do
        FUD::SavedFile.from_io(source, directory: directory, max_size: 16384)
      end

      Dir.children(File.join(directory, "files")).should be_empty
      Dir.children(File.join(directory, "tmp")).should be_empty

      {"", "not an image"}.each do |content|
        {"", "no-extension", "archive.fud-unknown", "photo.fud-unknown"}.each do |filename|
          upload = FUD::SavedFile.from_io(
            IO::Memory.new(content),
            directory: directory,
            max_size: 1024,
            filename: filename,
          )

          extension = File.extname(filename).downcase

          File.extname(upload.path).should eq(extension.empty? ? ".bin" : extension)
          upload.mime_type.should eq("application/octet-stream")
          File.read(upload.path).should eq(content)
        end
      end

      Dir.children(File.join(directory, "tmp")).should be_empty
    end
  end

  it "does not overwrite an existing public filename" do
    with_upload_directory do |directory|
      reader, writer = IO.pipe
      spawn do
        name = "#{Dir.children(File.join(directory, "tmp")).first}.png"
        parent = File.join(directory, "files", name[0].to_s, name[1].to_s, name[2].to_s)
        Dir.mkdir_p(parent)
        File.write(File.join(parent, name), "existing")
        writer << PNG_HEADER
      ensure
        writer.close
      end

      expect_raises(File::AlreadyExistsError) do
        FUD::SavedFile.from_io(
          reader,
          directory: directory,
          max_size: 1024,
          filename: "photo.png",
        )
      end

      files = Dir.glob(File.join(directory, "files", "**", "*.png"))
      files.size.should eq(1)
      File.read(files.first).should eq("existing")
      Dir.children(File.join(directory, "tmp")).should be_empty
    ensure
      reader.try(&.close)
      writer.try(&.close)
    end
  end

  it "cleans up when publication fails and rejects invalid limits before reading" do
    with_upload_directory do |directory|
      source = IO::Memory.new(PNG_HEADER)
      expect_raises(ArgumentError, "Maximum upload size must be positive") do
        FUD::SavedFile.from_io(source, directory: directory, max_size: 0)
      end
      source.pos.should eq(0)

      Dir.delete(File.join(directory, "files"))
      File.write(File.join(directory, "files"), "not a directory")
      expect_raises(File::Error) do
        FUD::SavedFile.from_io(source, directory: directory, max_size: 1024)
      end
      source.closed?.should be_false
      Dir.children(File.join(directory, "tmp")).should be_empty
    end
  end
end

private def with_upload_directory(&)
  directory = File.tempname("fud-upload-spec")
  {"tmp", "files"}.each { |name| Dir.mkdir_p(File.join(directory, name)) }

  yield directory
ensure
  if directory && Dir.exists?(directory)
    FileUtils.rm_r(directory)
  end
end
