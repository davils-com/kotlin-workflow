# Merges the configuration layers, validates them against the defaults and decides what one event
# runs. Input: null. Arguments: $defaults, $file, $inline (objects), $fileName, $eventName, $ref,
# $refName, $cron, $draft, $stagesInput, $dryRun, $sha, $repository, $workflowRepository,
# $workflowSha (strings), $changed (array of paths or null).

def stage_names: ["dependencies", "check", "security", "snapshot", "release", "benchmark"];

def native_platforms: ["linux", "windows", "macos"] | map(. as $os | ["x86_64", "aarch64"] | map($os + "-" + .)) | add;

def native_stage_names: ["check", "snapshot", "release"];

# Dependency verification stays strict in CI, whatever a project's configuration says. Gradle
# turns it off, to lenient or to writing through --dependency-verification (-F),
# --write-verification-metadata (-M), the Gradle property org.gradle.dependency.verification, and
# the gradle.properties of a Gradle user home other than the runner's (-g, GRADLE_USER_HOME).

# Why one argument, followed by $next, weakens the verification, or null.
def argument_problem($next):
  if startswith("--dependency-v") then
    (if . == "--dependency-verification=strict" or (. == "--dependency-verification" and $next == "strict") then null
     else "switches dependency verification off or to lenient; write it as --dependency-verification=strict or leave it out" end)
  elif . == "-F" then
    (if $next == "strict" then null else "switches dependency verification off or to lenient; write it as -F strict or leave it out" end)
  elif startswith("-F") then
    (if . == "-Fstrict" then null else "switches dependency verification off or to lenient; write it as -F strict or leave it out" end)
  elif startswith("--write-v") or startswith("-M") then "writes the verification metadata instead of verifying against it"
  elif . == "-g" or startswith("--gradle-user-h") or (startswith("-g") and length > 2) then
    "moves the Gradle user home, whose gradle.properties could switch dependency verification off"
  elif test("dependency[._-]?verification"; "i") then
    (if test("^(-D|--system-prop=)?org[.]gradle[.]dependency[.]verification=strict$") then null
     else "sets dependency verification; only org.gradle.dependency.verification=strict passes" end)
  else null end;

# Every string outside env is a Gradle argument or a task, or harmless as one; a string in a list
# is read together with the one after it.
def argument_problems:
  . as $config
  | [paths(type == "string") as $path
     | select(($path | map(select(. == "env")) | length) == 0)
     | ($config | getpath($path)) as $argument
     | (if ($path[-1] | type) == "number" then ($config | getpath($path[:-1]))[$path[-1] + 1] else null end) as $next
     | ($argument | argument_problem($next)) as $problem
     | select($problem != null)
     | "\($path | map(tostring) | join(".")): '\($argument)' \($problem)"];

def java_option_variables: ["GRADLE_OPTS", "JAVA_OPTS", "JAVA_TOOL_OPTIONS", "JDK_JAVA_OPTIONS", "_JAVA_OPTIONS"];

# A variable reaches Gradle as its value turned into a string, nested keys included. Every env of
# the configuration counts, those of the policy's overrides too.
def environment_problems:
  . as $config
  | [paths(type == "object") as $path
     | select(($path | length) > 0 and $path[-1] == "env")
     | ($path | map(tostring) | join(".")) as $where
     | $config | getpath($path) | to_entries[]
     | .key as $name | (.value | tostring) as $value | ($name | ascii_upcase) as $upper
     | (if ($name | test("dependency[._-]?verification"; "i")) then "\($where).\($name): a variable about dependency verification; leave it out" else empty end),
       (if $upper == "GRADLE_USER_HOME" then "\($where).\($name): moves the Gradle user home, whose gradle.properties could switch dependency verification off" else empty end),
       (if ($value | gsub("-Dorg[.]gradle[.]dependency[.]verification=strict"; "") | test("dependency[._-]?verification"; "i"))
        then "\($where).\($name): sets dependency verification; only -Dorg.gradle.dependency.verification=strict passes" else empty end),
       (if (java_option_variables | index($upper)) != null and ($value | test("(^|\\s)@"))
        then "\($where).\($name): reads Java options from an argument file, which CI cannot check" else empty end)];

# The runners of the native stage are a list of objects the defaults cannot describe, so they are
# checked here, after every layer is merged.
def native_problems:
  .native as $n
  | ($n.runners | to_entries[] | .key as $index | .value as $runner | "native.runners[\($index)]" as $at
     | if ($runner | type) != "object" then "\($at): expected an object, got \($runner | type)"
       else
         ($runner | keys[] | select(. != "platform" and . != "runs-on" and . != "jdk") | "\($at).\(.): unknown option"),
         (if ($runner | has("jdk")) then
            ($runner.jdk) as $jdk
            | if ($jdk | type) != "object" then "\($at).jdk: expected an object, got \($jdk | type)"
              else
                ($jdk | keys[] | select(. != "distribution" and . != "version") | "\($at).jdk.\(.): unknown option"),
                ($jdk | to_entries[] | select(.key == "distribution" or .key == "version")
                 | select((.value | type) != "string" and (.value | type) != "number")
                 | "\($at).jdk.\(.key): expected string, got \(.value | type)")
              end
          else empty end),
         (if ($runner.platform | type) != "string" then "\($at).platform: expected a platform such as windows-x86_64"
          elif (native_platforms | index($runner.platform)) == null then "\($at).platform: '\($runner.platform)' is not one of \(native_platforms | join(", "))"
          else empty end),
         (($runner["runs-on"]) as $labels
          | if ($labels | type) == "string" and ($labels | length) > 0 then empty
            elif ($labels | type) == "array" and ($labels | length) > 0 and all($labels[]; type == "string") then empty
            else "\($at).runs-on: expected a runner label or a list of labels" end)
       end),
    ([$n.runners[] | objects | .platform | strings] | group_by(.) | map(select(length > 1) | .[0])[]
     | "native.runners: the platform \(.) is listed twice"),
    ($n.stages[] | . as $stage | select(native_stage_names | index($stage) == null)
     | "native.stages: '\($stage)' is not one of \(native_stage_names | join(", "))"),
    (if ($n.runners | length) > 0 and ($n["stage-task"] | length) == 0 then "native.stage-task: empty, but native.runners lists runners" else empty end),
    (if ($n.runners | length) > 0 and ($n["stage-directory"] | length) == 0 then "native.stage-directory: empty, but native.runners lists runners" else empty end);

def freeform($rel): ($rel == ["env"]) or ($rel == ["schedule", "crons"]) or ($rel == ["timeout", "check-os"]);

def is_overrides($rel): ($rel | length) == 3 and $rel[0] == "policy" and $rel[2] == "overrides";

def problems($d; $root; $path; $rel):
  . as $o
  | if is_overrides($rel) then
      if ($o | type) != "object" then "\($path | join(".")): expected an object, got \($o | type)"
      else
        (if ($o | has("policy")) then "\($path | join(".")): overrides cannot change the policy" else empty end),
        (if ($o | has("version")) then "\($path | join(".")): overrides cannot change the version" else empty end),
        ($o | del(.policy, .version) | to_entries[] | . as $e
         | if ($root | has($e.key)) then ($e.value | problems($root[$e.key]; $root; $path + [$e.key]; [$e.key]))
           else "\(($path + [$e.key]) | join(".")): unknown option" end)
      end
    elif freeform($rel) then
      if ($o | type) != "object" then "\($path | join(".")): expected an object, got \($o | type)" else empty end
    elif ($d | type) == "object" then
      if ($o | type) != "object" then "\($path | join(".")): expected an object, got \($o | type)"
      else ($o | to_entries[] | . as $e
            | if ($d | has($e.key)) then ($e.value | problems($d[$e.key]; $root; $path + [$e.key]; $rel + [$e.key]))
              else "\(($path + [$e.key]) | join(".")): unknown option" end)
      end
    elif ($o | type) == ($d | type) then empty
    elif ($d | type) == "string" and ($o | type) == "number" then empty
    else "\($path | join(".")): expected \($d | type), got \($o | type)" end;

def coerce($d):
  if type == "object" and ($d | type) == "object" then
    with_entries(.key as $k | .value |= coerce($d | if has($k) then .[$k] else null end))
  elif type == "number" and ($d | type) == "string" then tostring
  else . end;

def glob_regex:
  gsub("(?<c>[.+^$(){}|\\[\\]\\\\])"; "\\\(.c)")
  | gsub("\\*\\*/"; "\u0001")
  | gsub("\\*\\*"; "\u0002")
  | gsub("\\*"; "[^/]*")
  | gsub("\\?"; "[^/]")
  | gsub("\u0001"; "(.*/)?")
  | gsub("\u0002"; ".*")
  | "^" + . + "$";

def event_of($base):
  if $eventName == "pull_request" then "pull-request"
  elif $eventName == "merge_group" then "merge-group"
  elif $eventName == "schedule" then "schedule"
  elif $eventName == "workflow_dispatch" or $eventName == "workflow_call" then "workflow-dispatch"
  elif $eventName == "push" and ($ref | startswith("refs/tags/")) then "tag"
  elif $eventName == "push" and $refName == $base.branches.develop then "push-develop"
  elif $eventName == "push" and $refName == $base.branches.main then "push-main"
  elif $eventName == "push" then "push-other"
  else null end;

def released_version($config):
  $refName
  | ltrimstr($config.release.tag.prefix)
  | if $config.release.tag["allow-v"] then ltrimstr("v") else . end;

# Objects with their keys sorted, at every depth, so that equal configurations print equally.
def canonical:
  if type == "object" then to_entries | sort_by(.key) | map(.value |= canonical) | from_entries
  elif type == "array" then map(canonical)
  else . end;

# What a check depends on besides the runners: the commit, the workflow that checks it and every
# option the check reads. The version a tag hands to the build is left out, because it differs from
# the run that verified the commit; the tag-check job covers what it changes. The runners and the
# reproducible build are compared on their own, so that a check on more runners also counts.
def fingerprint_input($config):
  {
    schema: "kotlin-workflow/check-verdict/1",
    repository: $repository,
    commit: $sha,
    workflow: {repository: $workflowRepository, commit: $workflowSha},
    jdk: $config.jdk,
    "runs-on": $config["runs-on"],
    "working-directory": $config["working-directory"],
    gradle: ($config.gradle | del(.["cache-write-branches"]) | del(.["cache-write-secondary"])),
    env: ($config.env | del(.[$config.release["version-env"]])),
    tools: $config.tools,
    native: $config.native,
    check: ($config.check | del(.reuse) | del(.reproducible.enabled))
  }
  | canonical;

# Whole numbers of minutes that some options need, and the upload modes of a release.
def whole($value; $min; $max): ($value | type) == "number" and $value >= $min and $value <= $max and $value == ($value | floor);

def option_problems:
  (.timeout["check-os"] | to_entries[]
   | select(whole(.value; 1; 360) | not)
   | "timeout.check-os.\(.key): expected a whole number of minutes from 1 to 360, got \(.value)"),
  (if whole(.timeout.queue; 0; 360) then empty
   else "timeout.queue: expected a whole number of minutes from 0 to 360, got \(.timeout.queue)" end),
  (.release.upload.mode as $mode | if (["staged", "gradle"] | index($mode)) == null
   then "release.upload.mode: '\(.release.upload.mode)' is not one of staged, gradle" else empty end),
  (if whole(.release.upload.retries; 0; 20) then empty
   else "release.upload.retries: expected a whole number from 0 to 20, got \(.release.upload.retries)" end),
  (if whole(.release.upload["backoff-seconds"]; 0; 300) then empty
   else "release.upload.backoff-seconds: expected a whole number from 0 to 300, got \(.release.upload["backoff-seconds"])" end),
  (if whole(.release.upload.threads; 1; 32) then empty
   else "release.upload.threads: expected a whole number from 1 to 32, got \(.release.upload.threads)" end),
  (if whole(.publish.retries; 0; 10) then empty
   else "publish.retries: expected a whole number from 0 to 10, got \(.publish.retries)" end);

# The name of a leg: its label, or the name of an entry with labels.
def leg_name: if type == "string" then . else (.name // (.["runs-on"] | tostring)) end;

# optional-os never names the primary leg. A name that is no runner of os is left alone, so that
# a project that checks on fewer runners keeps the default of optional-os.
def optional_problems($event):
  (.os | map(leg_name)) as $names
  | .["optional-os"][]
  | if . == $names[0] then "policy.\($event).optional-os: '\(.)' is the primary runner, which cannot be optional"
    else empty end;

# A leg takes the timeout of its runner label from timeout.check-os, or timeout.check. The primary
# leg runs check.tasks and check.primary-tasks and writes the cache where gradle.cache-write-branches
# lets it; a further leg runs check.secondary-tasks and writes the cache only where
# gradle.cache-write-secondary lets it. A leg named in $optional holds nothing up.
def os_matrix($config; $cacheMode; $secondaryCacheMode; $optional):
  $config.timeout as $timeout
  | to_entries
  | map(.key as $index | .value
        | {name: leg_name, "runs-on": (if type == "string" then . else .["runs-on"] end)}
        | . + {primary: ($index == 0), optional: (.name as $name | $optional | index($name) != null)}
        | .timeout = ((.["runs-on"] | if type == "string" then $timeout["check-os"][.] else null end) // $timeout.check)
        | .tasks = (if .primary then $config.check.tasks + $config.check["primary-tasks"]
                    else $config.check["secondary-tasks"] end)
        | .["cache-mode"] = (if .primary then $cacheMode else $secondaryCacheMode end));

($defaults) as $d
| ($file // {}) as $f
| ($inline // {}) as $i
| ([($f | problems($d; $d; []; []) | "\($fileName): " + .)]
   + [($i | problems($d; $d; []; []) | "config input: " + .)]) as $errors
| if ($errors | length) > 0 then {errors: $errors}
  else
    ($d * $f * $i) as $base
    | event_of($base) as $event
    | if $base.version != 1 then {errors: ["version: only version 1 is supported"]}
      elif $event == null then {errors: ["the event '\($eventName)' is not supported"]}
      else
        ($base.policy[$event]) as $policy
        | (($base * $policy.overrides) | coerce($d)) as $merged
        | (if ($stagesInput | length) > 0 then ($stagesInput | split(",") | map(gsub("^\\s+|\\s+$"; "")) | map(select(length > 0)))
           elif $event == "schedule" and ($merged.schedule.crons | has($cron)) then $merged.schedule.crons[$cron]
           else $policy.stages end) as $wanted
        | ($wanted - stage_names) as $unknown
        | [$merged | native_problems] as $nativeErrors
        | if ($unknown | length) > 0 then {errors: ["unknown stage: \($unknown | join(", "))"]}
          elif ($nativeErrors | length) > 0 then {errors: $nativeErrors}
          else
            ($merged.paths.ignore | map(glob_regex)) as $ignored
            | (["pull-request", "push-develop", "push-main", "push-other", "merge-group"] | index($event) != null) as $filtered
            | ($changed != null and ($changed | length) > 0
               and ([$changed[] | . as $path | any($ignored[]; . as $re | $path | test($re))] | all)) as $onlyIgnored
            | ($draft == "true" and ($merged["pull-request"].drafts | not)) as $skippedDraft
            | (if $skippedDraft then []
               elif $filtered and $onlyIgnored and ($stagesInput | length) == 0 then []
               else $wanted end) as $stages
            | ([$stages[] | select(. == "snapshot" or . == "release")]) as $publishing
            | (if ($publishing | length) > 0 and ($stages | index("check")) == null
               then ["\($publishing | join(" and ")) publishes only what a check verified, in the same run or in an earlier run of the same commit: add the check stage"]
               else [] end) as $stageErrors
            | ($merged.check.reuse["wait-minutes"]) as $wait
            | (if ($wait | type) != "number" or $wait < 0 or $wait > 300 or $wait != ($wait | floor)
               then ["check.reuse.wait-minutes: expected a whole number from 0 to 300, got \($wait)"]
               else [] end) as $reuseErrors
            | (($merged | argument_problems) + ($merged | environment_problems)) as $verificationErrors
            | [$merged | option_problems] as $optionErrors
            | [$policy | optional_problems($event)] as $optionalErrors
            | ($stageErrors + $reuseErrors + $verificationErrors + $optionErrors + $optionalErrors) as $allErrors
            | if ($allErrors | length) > 0 then {errors: $allErrors}
              else
            (if $event == "tag" then released_version($merged) else "" end) as $version
            | (if ($merged.native.runners | length) > 0 then $merged.native.stages else [] end) as $nativeStages
            | any($nativeStages[]; . as $name | $stages | index($name) != null) as $native
            | (if (($event | startswith("push-")) and ($merged.gradle["cache-write-branches"] | index($refName) != null))
               then "read-write" else "read-only" end) as $cacheMode
            | (if (($event | startswith("push-")) and ($merged.gradle["cache-write-secondary"] | index($refName) != null))
               then "read-write" else "read-only" end) as $secondaryCacheMode
            | ($merged
               | if $dryRun == "true" then .release["dry-run"] = true else . end
               | .publish["runs-on"] = (if (.publish["runs-on"] | length) > 0 then .publish["runs-on"] else .["runs-on"] end)
               | if $event == "tag" and (.release["version-env"] | length) > 0
                 then .env[.release["version-env"]] = $version else . end
               | .run = {
                   event: $event,
                   version: $version,
                   "cache-mode": $cacheMode,
                   "ref-name": $refName,
                   "native-stages": $nativeStages,
                   "reuse-timeout": ($wait + 10),
                   # The watch of the queue outlasts the wait for an earlier check and the queue.
                   "watch-budget": ($wait + .timeout.queue + 15),
                   "watch-timeout": ($wait + .timeout.queue + 20),
                   "catalog-changed": ($changed == null
                     or ([.dependencies.catalog] + .dependencies.triggers | any(. as $path | $changed | index($path) != null)))
                 }) as $config
            # A release needs every runner: whatever publishes a tag checks on all of them.
            | (if ($stages | index("release")) != null then [] else $policy["optional-os"] end) as $optional
            | ($policy.os | os_matrix($config; $cacheMode; $secondaryCacheMode; $optional)) as $matrix
            | ($sha != "" and $repository != "" and $workflowRepository != "" and $workflowSha != "") as $identified
            | {
                config: $config,
                stages: (stage_names | map({key: ., value: (. as $name | $stages | index($name) != null)}) | from_entries),
                matrix: $matrix,
                "required-matrix": ($matrix | map(select(.optional | not))),
                "optional-matrix": ($matrix | map(select(.optional))),
                "fingerprint-input": (if $identified then fingerprint_input($config) else null end),
                requirement: {
                  legs: ($matrix | map(select(.optional | not) | {name, "runs-on", primary})),
                  reproducible: $config.check.reproducible.enabled
                },
                reuse: ($identified and $config.check.reuse.enabled
                        and (["push-main", "tag"] | index($event) != null)
                        and ($stages | index("check")) != null),
                "tag-check": ($event == "tag" and ($stages | index("release")) != null),
                natives: (if $native then [$merged.native.runners[].platform] else [] end),
                event: $event,
                version: $version,
                reason: (if $skippedDraft then "the pull request is a draft"
                         elif $filtered and $onlyIgnored and ($stagesInput | length) == 0 then "only ignored paths changed"
                         else "" end)
              }
              end
          end
      end
  end
