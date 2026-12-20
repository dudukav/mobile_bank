require 'yaml'
require 'json'
require 'fileutils'

# CRD OpenAPI schemas are the source of the strict JSON schemas for kubeconform.
def strict_schema(schema)
  return schema unless schema.is_a?(Hash)

  if schema['nullable'] && schema['type'].is_a?(String)
    schema['type'] = [schema['type'], 'null']
  end
  if schema['properties'] && !schema.key?('additionalProperties') &&
     !schema['x-kubernetes-preserve-unknown-fields']
    schema['additionalProperties'] = false
  end
  schema.fetch('properties', {}).each_value { |value| strict_schema(value) }
  strict_schema(schema['items'])
  strict_schema(schema['additionalProperties'])
  %w[allOf anyOf oneOf].each do |key|
    schema.fetch(key, []).each { |value| strict_schema(value) }
  end
  schema
end

directory = ARGV.shift
# CustomResourceDefinition itself is recursive and is absent from the standalone
# Kubernetes schema registry; use the OpenAPI v3 definitions of the target version.
kubernetes_openapi = JSON.parse(File.read(ARGV.shift))
definitions = kubernetes_openapi.fetch('components').fetch('schemas')
definitions.each_value { |schema| strict_schema(schema) }
root = {
  '$schema' => 'http://json-schema.org/draft-07/schema#',
  '$ref' => '#/definitions/io.k8s.apiextensions-apiserver.pkg.apis.apiextensions.v1.CustomResourceDefinition',
  'definitions' => definitions
}
path = File.join(directory, 'apiextensions.k8s.io')
FileUtils.mkdir_p(path)
File.write(File.join(path, 'customresourcedefinition_v1.json'),
           JSON.generate(root).gsub('#/components/schemas/', '#/definitions/'))

ARGV.each do |file|
  YAML.load_stream(File.read(file)).compact.each do |resource|
    next unless resource['kind'] == 'CustomResourceDefinition'

    spec = resource.fetch('spec')
    group = spec.fetch('group')
    kind = spec.fetch('names').fetch('kind').downcase
    path = File.join(directory, group)
    FileUtils.mkdir_p(path)
    spec.fetch('versions').each do |version|
      next unless version['served']

      schema = version.fetch('schema').fetch('openAPIV3Schema')
      # Kubernetes supplies these fields even if a CRD only declares spec.
      properties = schema['properties'] ||= {}
      properties['apiVersion'] ||= {'type' => 'string'}
      properties['kind'] ||= {'type' => 'string'}
      properties['metadata'] ||= {'type' => 'object'}
      strict_schema(schema)
      target = File.join(path, "#{kind}_#{version.fetch('name')}.json")
      File.write(target, JSON.generate(schema))
    end
  end
end
