# Copyright (c) Velaura AI.
# SPDX-License-Identifier: BSD-3-Clause-Clear

# frozen_string_literal: true

require "minitest/autorun"
require "fileutils"
require "pathname"
require "tmpdir"

# bin/mise links the mise binary into .tmp/mise-shim-*/mise on every run. Jobs that start
# together (./bin/regress runs several in parallel) must not fail on that shared link.
class TestBinMiseShim < Minitest::Test
  BIN_MISE = Pathname.new(__dir__).join("../../../bin/mise").realpath
  RUNS = 40

  def setup
    @root = Pathname.new(Dir.mktmpdir("bin_mise_test"))
    FileUtils.mkdir_p(@root / "bin")
    FileUtils.cp(BIN_MISE, @root / "bin" / "mise")
    @cache = @root / "cache"
    # The path bin/mise expects; an existing file means it skips the download.
    fake = @cache / "mise" / mise_version
    FileUtils.mkdir_p(File.dirname(fake))
    File.write(fake, "#!/bin/sh\nexit 0\n")
    FileUtils.chmod(0o755, fake)

    # GNU ln -sf replaces a link atomically, but uutils ln (Ubuntu 26.04, the CI runners)
    # removes it and then creates it, so two runs can both remove and one then fails with
    # "Already exists". This ln does the same, with a pause that widens the window.
    @fake_bin = @root / "fake-bin"
    FileUtils.mkdir_p(@fake_bin)
    real_ln = ENV.fetch("PATH").split(File::PATH_SEPARATOR).map { |d| File.join(d, "ln") }
                 .find { |p| File.executable?(p) } or flunk("no ln on PATH")
    File.write(@fake_bin / "ln", <<~SH)
      #!/bin/sh
      if [ "$1" = "-sf" ]; then
        rm -f "$3"
        sleep 0.05
        exec #{real_ln} -s "$2" "$3"
      fi
      exec #{real_ln} "$@"
    SH
    FileUtils.chmod(0o755, @fake_bin / "ln")
  end

  def teardown
    FileUtils.remove_entry(@root)
  end

  def mise_version
    BIN_MISE.read[/MISE_INSTALL_PATH="\$cache_home\/(mise-[^"]+)"/, 1] or
      flunk("could not find MISE_INSTALL_PATH in bin/mise")
  end

  def run_concurrently
    env = { "XDG_CACHE_HOME" => @cache.to_s,
            "PATH" => "#{@fake_bin}#{File::PATH_SEPARATOR}#{ENV.fetch("PATH")}" }
    pids = Array.new(RUNS) do |i|
      Process.spawn(env, (@root / "bin" / "mise").to_s, "--version",
                    out: File::NULL, err: (@root / "err#{i}").to_s)
    end
    pids.each_with_index.filter_map do |pid, i|
      _, status = Process.wait2(pid)
      "run #{i}: #{(@root / "err#{i}").read.strip}" unless status.success?
    end
  end

  def assert_all_succeeded(failures)
    assert_empty failures, "#{failures.size} of #{RUNS} runs failed; first: #{failures.first}"
  end

  def test_concurrent_runs_with_no_shim_all_succeed
    assert_all_succeeded run_concurrently
  end

  def test_concurrent_runs_with_existing_shim_all_succeed
    run_concurrently
    assert_all_succeeded run_concurrently
  end

  def test_concurrent_runs_replace_a_stale_shim
    shim_dir = (@root / ".tmp" / "mise-shim-#{mise_version}").to_s
    FileUtils.mkdir_p(shim_dir)
    File.symlink("/nonexistent/old-mise", File.join(shim_dir, "mise"))
    assert_all_succeeded run_concurrently
    assert_equal (@cache / "mise" / mise_version).to_s, File.readlink(File.join(shim_dir, "mise"))
    assert_empty Dir.glob(File.join(shim_dir, "mise.*")), "temporary links left behind"
  end

  def test_shim_points_at_the_mise_binary
    run_concurrently
    shim = Dir.glob("#{@root}/.tmp/mise-shim-*/mise").first
    refute_nil shim, "no shim created"
    assert_equal (@cache / "mise" / mise_version).to_s, File.readlink(shim)
  end
end
