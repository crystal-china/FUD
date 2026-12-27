require "./spec_helper"

describe "parallel upload publication" do
  it "publishes independent complete files without sharing a transmission lock" do
    directory = File.tempname("fud-parallel")
    {"files", "tmp"}.each { |name| Dir.mkdir_p(File.join(directory, name)) }
    context = Fiber::ExecutionContext::Parallel.new("fud-spec", 2)
    results = Channel(FUD::Upload | Exception).new(16)
    16.times do |index|
      context.spawn do
        content = "\x89PNG\r\n\x1a\n\x00\x00\x00\x0d#{index}"
        results.send(FUD::Upload.save(IO::Memory.new(content), directory: directory, max_size: 1024))
      rescue ex
        results.send(ex)
      end
    end
    uploads = Array.new(16) do
      result = results.receive
      raise result if result.is_a?(Exception)
      result
    end
    uploads.map(&.path).uniq.size.should eq(16)
    uploads.each { |upload| File.size(upload.path).should eq(upload.size) }
    Dir.children(File.join(directory, "tmp")).should be_empty
  ensure
    FileUtils.rm_r(directory) if directory && Dir.exists?(directory)
  end
end
