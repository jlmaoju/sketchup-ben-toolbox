# frozen_string_literal: true

module BenRhinoCmds
  module Units
    module_function

    def parse(text)
      input = text.to_s.strip
      raise ArgumentError if input.empty?

      length = input.to_l
      raise ArgumentError unless length

      value = length.to_f
      raise ArgumentError unless value.finite?

      value
    rescue ArgumentError, TypeError
      raise ArgumentError, "无法识别长度「#{text}」"
    end

    def coordinates(text, axes)
      raise ArgumentError, '至少开启一个坐标轴' if axes.empty?

      # A single length may include the decimal separator of the user's locale.
      values = axes.size == 1 ? [text] : text.split(/[,，]/, -1)
      if values.size == axes.size
        return values.map { |value| parse(value) }
      elsif values.size == 3 && axes.size > 1
        return values.map { |value| parse(value) }.values_at(*axes)
      end

      raise ArgumentError, "请按开启顺序输入 #{axes.size} 个坐标，或输入完整 XYZ"
    end

    def length(inches)
      Sketchup.format_length(inches)
    end

    def area(square_inches)
      Sketchup.format_area(square_inches)
    end
  end
end
