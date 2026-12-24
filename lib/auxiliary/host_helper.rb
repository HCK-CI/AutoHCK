# frozen_string_literal: true

# AutoHCK module
module AutoHCK
  # Helper module
  module Helper
    def run_cmd(...)
      ResourceScope.open { CmdRun.new(_1, @logger, ...) }
    end

    def file_gsub(src, dst, gsub_list)
      content = File.read(src)
      File.write(dst, content.gsub(Regexp.union(gsub_list.keys), gsub_list))
    end
  end
end
