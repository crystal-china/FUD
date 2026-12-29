module FUD
  class Server < HTTP::Server
    def initialize(handlers, *, @read_timeout : Time::Span, @write_timeout : Time::Span)
      unless @read_timeout > Time::Span.zero && @write_timeout > Time::Span.zero
        raise ArgumentError.new("Socket timeouts must be positive")
      end
      super(HTTP::Server.build_middleware(handlers))
    end

    protected def dispatch(io)
      io.read_timeout = @read_timeout if io.responds_to?(:read_timeout=)
      io.write_timeout = @write_timeout if io.responds_to?(:write_timeout=)
      super
    end
  end
end
