require 'yaml'
require 'fileutils'

directory = ARGV.shift
FileUtils.mkdir_p(directory)
ARGV.each_with_index do |file, index|
  YAML.load_stream(File.read(file)).compact.each do |resource|
    next unless resource['kind'] == 'PrometheusRule'

    name = resource.fetch('metadata').fetch('name')
    File.write(File.join(directory, "#{index}-#{name}.yaml"), YAML.dump(resource.fetch('spec')))
  end
end
