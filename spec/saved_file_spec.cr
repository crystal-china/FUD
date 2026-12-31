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
  it "streams a non-seekable source and returns a saved file without losing its header" do
    with_upload_directory do |directory|
      content = PNG_HEADER + "x" * (128 * 1024)
      input = IO::Memory.new("skip" + content)
      input.skip(4)
      source = UploadSource.new(input)

      upload = FUD::SavedFile.from_io(source, directory: directory, max_size: 256 * 1024)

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

  it "stores each supported format unchanged with a detected extension" do
    with_upload_directory do |directory|
      {
        {"\xff\xd8\xff\xe0\x00\x10JFIF\x00\x01", ".jpg", "image/jpeg"},
        {PNG_HEADER, ".png", "image/png"},
        {"GIF89a\x01\x00\x01\x00\x00\x00", ".gif", "image/gif"},
        {"RIFF\x16\x00\x00\x00WEBP", ".webp", "image/webp"},
        {"\x00\x00\x00\x10ftypavif", ".avif", "image/avif"},
        {"BM" + "\x00" * 10, ".bmp", "image/bmp"},
        {"II\x2a\x00" + "\x00" * 8, ".tiff", "image/tiff"},
      }.each do |content, extension, mime_type|
        upload = FUD::SavedFile.from_io(IO::Memory.new(content), directory: directory, max_size: 1024)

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

  it "removes partial files after read failures and accepts other content as binary" do
    with_upload_directory do |directory|
      source = UploadSource.new(IO::Memory.new("x" * 8192), fail_after: 1)
      expect_raises(IO::Error, "Interrupted upload") do
        FUD::SavedFile.from_io(source, directory: directory, max_size: 16384)
      end

      Dir.children(File.join(directory, "files")).should be_empty
      Dir.children(File.join(directory, "tmp")).should be_empty

      {"", "not an image", "<svg/>", "%PDF-1.7"}.each do |content|
        upload = FUD::SavedFile.from_io(
          IO::Memory.new(content),
          directory: directory,
          max_size: 1024,
        )

        File.extname(upload.path).should eq(".bin")
        upload.mime_type.should eq("application/octet-stream")
        File.read(upload.path).should eq(content)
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
        FUD::SavedFile.from_io(reader, directory: directory, max_size: 1024)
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
