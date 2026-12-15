Code.require_file("review_summary.exs", __DIR__)

defmodule Review do
  alias Sobelow.Benchmark.{ReviewInputs, ReviewSummary}
  alias Sobelow.Report

  def run([flags, report, baseline]) do
    unless report in ["true", "false"], do: fail("Set report to true or false.")
    {base_sha, head_sha} = revisions()
    {root, options} = options(flags)
    checkout("base", base_sha)
    checkout("head", head_sha)
    trusted = baseline(baseline)
    opts = [baseline: trusted, as_of: Date.utc_today(), strict: true, threshold: :low] ++ options
    base = scan("base", root, opts)
    head = scan("head", root, opts)

    {markdown, status} =
      ReviewSummary.compare(
        File.read!(trusted),
        Report.render(base, "json-v2"),
        Report.render(head, "json-v2")
      )

    cond do
      status == 2 ->
        publish(markdown, status, nil)

      report == "true" and write_sarif(head) != :ok ->
        message = "**Cannot create results.sarif.** Check for an existing file."
        publish(message <> "\n\n" <> markdown, 2, nil)

      true ->
        publish(markdown, status, annotations(base, head, base_sha, head_sha))
    end
  catch
    {:unavailable, message} ->
      publish("## Sobelow review\n\n**Comparison unavailable.** " <> message, 2, nil)
  end

  defp fail(message), do: throw({:unavailable, message})

  defp write_sarif(head) do
    # SARIF locations are relative to the repository even when --root selects a subdirectory.
    sarif = Report.render(%{head | root: Path.expand("head")}, "sarif")
    output = Path.join(System.fetch_env!("GITHUB_WORKSPACE"), "results.sarif")

    File.write(output, sarif, [:exclusive])
  end

  defp publish(markdown, status, warnings) do
    File.write!("summary.md", [summary(markdown), "\n"])
    File.write!("annotations", if(warnings, do: [warnings, "\n"], else: ""))
    File.write!("status", Integer.to_string(status))
  end

  # The runner discards an entire step summary over 1 MiB. Keep the totals and complete lines.
  @summary_limit 1024 * 1024
  @truncated "\n\n_Details truncated to fit the job summary._"
  defp summary(markdown) when byte_size(markdown) < @summary_limit, do: markdown

  defp summary(markdown) do
    bytes = @summary_limit - byte_size(@truncated) - 1
    lines = markdown |> binary_part(0, bytes) |> :binary.split("\n", [:global])
    [Enum.join(Enum.drop(lines, -1), "\n"), @truncated]
  end

  defp revisions do
    with "pull_request" <- System.get_env("GITHUB_EVENT_NAME"),
         {:ok, bytes} <- File.read(System.get_env("GITHUB_EVENT_PATH", "")),
         {:ok, %{"pull_request" => %{"base" => %{"sha" => base}, "head" => %{"sha" => head}}}} <-
           Jason.decode(bytes),
         true <-
           Enum.all?([base, head], &(is_binary(&1) and Regex.match?(~r/\A[0-9a-f]{40}\z/, &1))) do
      {base, head}
    else
      _ -> fail("Review mode requires a pull_request event with base and head commits.")
    end
  end

  defp git(args, env \\ []) do
    repo = System.fetch_env!("GITHUB_WORKSPACE")

    git_options = [
      "-c",
      "safe.directory=#{repo}",
      "-C",
      repo,
      "--no-replace-objects",
      "--literal-pathspecs"
    ]

    System.cmd("git", git_options ++ args, env: env)
  end

  # A private index avoids touching the checkout. git archive would honor export-ignore.
  defp checkout(side, sha) do
    dir = Path.expand(side)
    File.mkdir!(dir)
    env = [{"GIT_WORK_TREE", dir}, {"GIT_INDEX_FILE", dir <> ".index"}]

    case git(["read-tree", "--no-sparse-checkout", "--reset", "-u", sha], env) do
      {_, 0} -> :ok
      _ -> fail("Cannot read the #{side} commit. Use actions/checkout with fetch-depth: 0.")
    end

    # The scanner follows links. Never let a tree reach the other revision or runner files.
    {targets, status} =
      System.cmd("find", [dir, "-type", "l", "-exec", "realpath", "-ez", "--", "{}", "+"])

    links = String.split(targets, <<0>>, trim: true)

    unless status == 0 and Enum.all?(links, &String.starts_with?(&1, dir <> "/")) do
      fail("A symlink could not be resolved inside the #{side} checkout.")
    end
  end

  defp baseline("") do
    File.write!("empty.json", ~s({"version":2,"entries":[]}))
    Path.expand("empty.json")
  end

  defp baseline(path) do
    unless ReviewInputs.relative?(path), do: fail("Use a repository-relative baseline path.")
    file = Path.expand(Path.join("base", path))
    unless File.regular?(file), do: fail("The baseline is missing from the base commit.")
    file
  end

  defp options(flags) do
    switches = [
      root: :string,
      ignore: :string,
      only: :string,
      exit: :string,
      strict: :boolean,
      private: :boolean,
      config: :boolean,
      threshold: :string,
      no_router: :boolean,
      workspace: :boolean,
      include_scripts: :boolean,
      include_mix_tasks: :boolean
    ]

    {parsed, [], invalid} =
      OptionParser.parse(OptionParser.split(flags),
        strict: switches,
        aliases: [r: :root, i: :ignore]
      )

    if parsed[:strict] == false or parsed[:private] == false or parsed[:config] == true or
         parsed[:threshold] not in [nil, "low"] do
      fail("Reviews require private, strict scans without config files at threshold low.")
    end

    root = Keyword.get(parsed, :root, ".")
    unless ReviewInputs.relative?(root), do: fail("Use a repository-relative --root path.")

    # As in the Sobelow CLI, a bare --exit means low.
    default =
      case invalid do
        [] -> "high"
        [{"--exit", nil}] -> "low"
        _ -> fail("Unsupported review flags. See the review options in the Action README.")
      end

    level =
      Map.fetch!(
        %{"high" => :high, "medium" => :medium, "low" => :low},
        Keyword.get(parsed, :exit, default)
      )

    opts = Keyword.take(parsed, [:workspace, :include_scripts, :include_mix_tasks])

    {root,
     [
       exit: level,
       router: if(parsed[:no_router], do: :none),
       only: names(parsed[:only]),
       ignore: names(parsed[:ignore])
     ] ++ opts}
  rescue
    _ -> fail("Unsupported review flags. See the review options in the Action README.")
  end

  defp names(nil), do: []
  defp names(names), do: String.split(names, ",")

  defp scan(side, root, options) do
    case Sobelow.scan([root: Path.expand(Path.join(side, root))] ++ options) do
      {:ok, report} ->
        report

      {:error, _} ->
        fail("Cannot scan the #{side} project. Check the root, selected rules and v2 baseline.")
    end
  end

  # Compare the full commits above. Only annotate lines added by the PR since its fork point.
  defp annotations(base, head, base_sha, head_sha) do
    known = MapSet.new(base.findings ++ Enum.map(base.suppressed, & &1.finding), & &1.semantic_id)
    new = Enum.reject(head.findings, &MapSet.member?(known, &1.semantic_id))
    diff = ["diff", "--no-ext-diff", "--no-textconv", "--no-color"]
    range = base_sha <> "..." <> head_sha

    with [_ | _] <- new,
         {files, 0} <-
           git(diff ++ ["--name-only", "-z", "--find-renames", "--diff-filter=AM", range]) do
      changed = MapSet.new(String.split(files, <<0>>, trim: true))

      # The runner records at most ten warnings per step. Keep the full count in the summary.
      added =
        new
        |> Enum.sort_by(&Map.fetch!(%{high: 0, medium: 1, low: 2}, &1.confidence))
        |> Stream.chunk_by(& &1.path)
        |> Stream.flat_map(fn [item | _] = items ->
          file = Path.relative_to(Path.join(head.root, item.path), Path.expand("head"))

          if MapSet.member?(changed, file) do
            lines = added_lines(diff ++ ["--unified=0", range, "--", file])
            Enum.filter(items, fn finding -> Enum.any?(lines, &(finding.vuln_line_no in &1)) end)
          else
            []
          end
        end)
        |> Enum.take(10)

      Report.render(%{head | findings: added}, "github", github_workspace: Path.expand("head"))
    else
      _ -> nil
    end
  end

  defp added_lines(args) do
    case git(args) do
      {patch, 0} ->
        for [_, first, count] <- Regex.scan(~r/^@@ -\d+(?:,\d+)? \+(\d+),?(\d*) @@/m, patch),
            count != "0" do
          start = String.to_integer(first)
          length = if count == "", do: 1, else: String.to_integer(count)
          start..(start + length - 1)
        end

      _ ->
        []
    end
  end
end

Review.run(System.argv())
