# frozen_string_literal: true

require_relative 'units'

module BenRhinoCmds
  class Options
    SECTION = 'BenRhinoCmds'
    Field = Struct.new(:key, :label, :default, :choices, :kind)
    YES_NO = { false => '否', true => '是' }.freeze
    FRAMES = { world: '世界', axes: '当前坐标轴' }.freeze
    OUTPUTS = { solid: '实体', wire: '线框' }.freeze
    STARTUP_FIELDS = [Field.new(:show_on_start, '启动时弹出选项', true, YES_NO)].freeze

    def self.toolbox
      new('Ben 工具箱设置', STARTUP_FIELDS)
    end

    def initialize(command, fields)
      @command = command
      @fields = fields
      @values = fields.to_h { |field| [field.key, load_value(field)] }
    end

    def [](key)
      @values.fetch(key)
    end

    def summary
      @fields.map { |field| "#{field.label}=#{display(field)}" }.join(' ')
    end

    def empty?
      @fields.empty?
    end

    def write_number(key, value)
      field = @fields.find { |item| item.key == key }
      save(key => parse(field, value))
    end

    def inputbox
      input = UI.inputbox(@fields.map(&:label), @fields.map { |field| input_default(field) },
                          @fields.map { |field| field.choices ? field.choices.values.join('|') : '' }, @command)
      return false unless input

      save(@fields.zip(input).to_h { |field, value| [field.key, parse(field, value)] })
      true
    end

    private

    def display(field)
      value = self[field.key]
      return field.choices.fetch(value) if field.choices
      return value.to_s if field.kind == :integer

      Units.length(value)
    end

    def input_default(field)
      return display(field) if field.choices || field.kind == :integer

      self[field.key].to_l
    end

    def parse(field, text)
      if field.choices
        match = field.choices.find { |key, label| label == text || key.to_s.casecmp?(text) }
        return match.first if match

        raise ArgumentError, "「#{field.label}」可选 #{field.choices.values.join('／')}"
      end

      if field.kind == :integer
        return text.to_i if /\A[0-9]+\z/.match?(text.to_s) && text.to_i.positive?

        raise ArgumentError, "「#{field.label}」须为正整数"
      end

      length = text.is_a?(::Length) || text.is_a?(Numeric) ? text.to_f : Units.parse(text)
      raise ArgumentError, "「#{field.label}」须大于等于零" if length.negative? && field.kind != :signed

      length
    end

    def stored(value)
      value.is_a?(Symbol) ? value.to_s : value
    end

    def load_value(field)
      value = Sketchup.read_default(SECTION, "#{@command}.#{field.key}", stored(field.default))
      if field.choices
        match = field.choices.keys.find { |key| stored(key) == value }
        match.nil? ? field.default : match
      else
        return field.default unless value.is_a?(Numeric) && value.finite?
        return value.is_a?(Integer) && value.positive? ? value : field.default if field.kind == :integer

        value >= 0 || field.kind == :signed ? value.to_f : field.default
      end
    end

    def save(changes)
      changes.each do |key, value|
        next if @values[key] == value

        Sketchup.write_default(SECTION, "#{@command}.#{key}", stored(value))
        @values[key] = value
      end
    end
  end
end
