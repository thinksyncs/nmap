require 'webrick'

# WEBrick merges each HTTPServer's own options over these defaults.
WEBrick::Config::HTTP[:ServerSoftware] =
  File.read(File.join(__dir__, 'server-software.txt')).chomp
