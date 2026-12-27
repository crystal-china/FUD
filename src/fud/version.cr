module FUD
  VERSION = {{ `shards version "#{__DIR__}"`.chomp.stringify }}
end
