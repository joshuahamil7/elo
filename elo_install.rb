#!/usr/bin/env ruby
require 'fileutils'
require 'open-uri'

install_dir = ENV['ELO_INSTALL_DIR'] || File.expand_path('~/.local/bin')
target = File.join(install_dir, 'elo')
repo_url = 'https://raw.githubusercontent.com/joshuahamil7/elo/refs/heads/main/elo.rb'

print "Installing elo to #{target}... "
FileUtils.mkdir_p(install_dir)
src = File.exist?('elo.rb') ? File.read('elo.rb') : URI.open(repo_url).read
src = "#!/usr/bin/env ruby\n" + src unless src.start_with?('#!/usr/bin/env ruby')
File.write(target, src)
File.chmod(0755, target)
puts "done"

missing = []
missing << 'nasm' unless system('command -v nasm >/dev/null 2>&1')
missing << 'gcc or clang' unless %w[gcc clang].any? { |c| system("command -v #{c} >/dev/null 2>&1") }
puts "Warning: install #{missing.join(' and ')} to run or build binaries." unless missing.empty?

puts "\nWelcome to Elo! Try:"
puts "  elo repl"
puts "  elo eval \"10 kg 9.80665 m/s^2 * .\""
puts "Note: add #{install_dir} to your PATH" unless ENV['PATH'].to_s.split(':').include?(install_dir)
