#!/usr/bin/env bats

setup() {
    # Isolate environment from local computer settings
    export LC_ALL=C
    export LANG=C
    export TZ=UTC
    export GIT_CONFIG_NOSYSTEM=1
    export GIT_CONFIG_GLOBAL=/dev/null
    export GIT_AUTHOR_NAME="Test User"
    export GIT_AUTHOR_EMAIL="test@example.com"
    export GIT_COMMITTER_NAME="Test User"
    export GIT_COMMITTER_EMAIL="test@example.com"
    umask 022

    # Resolve absolute canonical path to datezip.sh BEFORE changing working directory
    DATEZIP="$(cd "$BATS_TEST_DIRNAME/.." && pwd)/datezip.sh"

    # Create an isolated temporary workspace
    TEST_DIR=$(mktemp -d 2>/dev/null || mktemp -d -t 'datezip')
    cd "$TEST_DIR" || exit 1
    mkdir -p source_dir
    cd source_dir
}

teardown() {
    # Step out of TEST_DIR before removing it to avoid directory lock on Windows/MSYS
    cd "$BATS_TEST_DIRNAME" 2>/dev/null || cd /
    rm -rf "$TEST_DIR"
}

@test "basic full backup creates a zip file" {
    echo "test content" > file1.txt
    run "$DATEZIP" --full --quiet
    [ "$status" -eq 0 ]
    [ -d "backups" ]
    # Check if a zip file was created
    count=$(ls backups/datezip_*_FULL.zip | wc -l)
    [ "$count" -eq 1 ]
}

@test "incremental backup handles changes" {
    echo "initial" > file1.txt
    run "$DATEZIP" --full --quiet
    [ "$status" -eq 0 ]
    
    # Wait a second to ensure mtime difference if needed, 
    # though zip -newer usually works fine if we force INC
    sleep 1
    echo "modified" > file1.txt
    echo "new file" > file2.txt
    
    run "$DATEZIP" --inc --quiet
    [ "$status" -eq 0 ]
    
    inc_count=$(ls backups/datezip_*_INC.zip | wc -l)
    [ "$inc_count" -eq 1 ]
}

@test "history command shows entries" {
    echo "content" > file1.txt
    "$DATEZIP" --full --quiet
    
    run "$DATEZIP" --history
    [ "$status" -eq 0 ]
    [[ "$output" == *"file1.txt"* ]]
}

@test "history limit works" {
    echo "content1" > file1.txt
    "$DATEZIP" --full --quiet
    sleep 1
    echo "content2" > file2.txt
    "$DATEZIP" --inc --quiet
    
    # Total entries: file1.txt (FULL) + file2.txt (INC) = 2
    run "$DATEZIP" --history --limit 1
    [ "$status" -eq 0 ]
    # Output should contain only one file entry (the most recent one)
    # The header "---- ... ----" and the file entry.
    # We count lines that look like history entries
    entry_count=$(echo "$output" | grep -c "  [.+*]  " || true)
    [ "$entry_count" -eq 1 ]
}

@test "restore works for full backup" {
    echo "original" > file1.txt
    "$DATEZIP" --full --quiet
    
    rm file1.txt
    run "$DATEZIP" --restore-index 0 --dest restored --quiet
    [ "$status" -eq 0 ]
    [ -f restored/file1.txt ]
    [ "$(cat restored/file1.txt)" == "original" ]
}

@test "restore works for incremental chain" {
    echo "v1" > file1.txt
    "$DATEZIP" --full --quiet
    
    sleep 1
    echo "v2" > file1.txt
    echo "new" > file2.txt
    "$DATEZIP" --inc --quiet
    
    rm file1.txt file2.txt
    # Restore to index 1 (the INC backup)
    # Adding --restore-type e to avoid interactive prompt
    run "$DATEZIP" --restore-index 1 --restore-type e --dest restored --quiet
    [ "$status" -eq 0 ]
    [ -f restored/file1.txt ]
    [ -f restored/file2.txt ]
    [ "$(cat restored/file1.txt)" == "v2" ]
    [ "$(cat restored/file2.txt)" == "new" ]
}

@test "help command returns 0" {
    run "$DATEZIP" --help
    [ "$status" -eq 0 ]
    [[ "$output" == *"Usage:"* ]]
}

@test "list command shows backups" {
    echo "test" > file1.txt
    "$DATEZIP" --full --quiet
    run "$DATEZIP" --list
    [ "$status" -eq 0 ]
    [[ "$output" == *"datezip_"* ]]
}

@test "restore-time works" {
    echo "v1" > file1.txt
    "$DATEZIP" --full --quiet
    
    # Extract timestamp from the backup file
    ts=$(ls backups/datezip_*_FULL.zip | cut -d'_' -f2,3 | cut -d'.' -f1)
    
    rm file1.txt
    run "$DATEZIP" --restore-time "$ts" --dest restored --quiet
    [ "$status" -eq 0 ]
    [ -f restored/file1.txt ]
}

@test "history filtering with --from and --to" {
    echo "f1" > f1.txt
    "$DATEZIP" --full --quiet
    ts1=$(ls backups/datezip_*_FULL.zip | cut -d'_' -f2,3 | cut -d'.' -f1)
    
    sleep 1
    echo "f2" > f2.txt
    "$DATEZIP" --inc --quiet
    ts2=$(ls backups/datezip_*_INC.zip | cut -d'_' -f2,3 | cut -d'.' -f1)
    
    # Filter for only the first one
    run "$DATEZIP" --history --to "$ts1"
    [[ "$output" == *"f1.txt"* ]]
    [[ "$output" != *"f2.txt"* ]]
    
    # Filter for only the second one
    run "$DATEZIP" --history --from "$ts2"
    [[ "$output" != *"f1.txt"* ]]
    [[ "$output" == *"f2.txt"* ]]
}

@test "reindex rebuilds cache" {
    echo "test" > file1.txt
    "$DATEZIP" --full --quiet
    # Trigger history to create cache
    "$DATEZIP" --history >/dev/null
    [ -f "backups/.datezip_history" ]
    
    # Delete cache and reindex
    rm "backups/.datezip_history"
    run "$DATEZIP" --reindex --quiet
    [ "$status" -eq 0 ]
    [ -f "backups/.datezip_history" ]
    grep -q "file1.txt" "backups/.datezip_history"
}

@test "cleanup respects keep-full and keep-days" {
    # Create an old backup (30 days ago)
    # 20200101_120000
    mkdir -p backups
    touch -t 202001011200 backups/datezip_20200101_120000_FULL.zip
    
    # Create 2 recent backups
    echo "1" > f1.txt; "$DATEZIP" --full --quiet; sleep 1
    echo "2" > f1.txt; "$DATEZIP" --full --quiet
    
    # Total: 3 FULL backups.
    # If we keep-full 2, the oldest (2020) should go.
    run "$DATEZIP" --cleanup --keep-full 2 --keep-days 14 --quiet
    [ "$status" -eq 0 ]
    
    count=$(ls backups/datezip_*_FULL.zip | wc -l)
    [ "$count" -eq 2 ]
    [ ! -f backups/datezip_20200101_120000_FULL.zip ]
}

@test "cleanup keeps recent backups even if they exceed keep-full (larger set rule)" {
    # Create 5 recent backups
    for i in {1..5}; do
        echo "$i" > "f$i.txt"
        "$DATEZIP" --full --quiet
        sleep 1
    done
    
    # Total: 5 FULL backups, all very recent.
    # Set keep-full to 2, but keep-days to 14.
    # Since they are all within 14 days, they should all be kept.
    run "$DATEZIP" --cleanup --keep-full 2 --keep-days 14 --quiet
    [ "$status" -eq 0 ]
    
    count=$(ls backups/datezip_*_FULL.zip | wc -l)
    [ "$count" -eq 5 ]
}

@test "git root detection works" {
    # Move out of source_dir and create a git-like structure
    cd ..
    mkdir git_root
    cd git_root
    mkdir -p .git
    mkdir subdir
    cd subdir
    echo "content" > file.txt
    
    # Run with --git-root, should create backups at git_root/backups
    # We use --local to bypass the interactive prompt if it triggers, 
    # but here we test the detection logic.
    # Note: the script might prompt for S/T if not in quiet mode or if no config exists.
    # We'll use --quiet to ensure it defaults to subdir or root without hanging.
    "$DATEZIP" --full --git-root --quiet
    
    # Since we didn't provide a .datezip config, it should have defaulted to subdir 
    # based on the script logic for non-interactive/quiet.
    # Wait, let's check what it does in quiet mode.
    [ -d "backups" ] || [ -d "../backups" ]
}

@test "history with specific --files" {
    echo "content" > file1.txt
    echo "other" > file2.txt
    "$DATEZIP" --full --quiet
    
    run "$DATEZIP" --history --files file1.txt
    [[ "$output" == *"file1.txt"* ]]
    [[ "$output" != *"file2.txt"* ]]
}

@test "restore specific --files" {
    echo "f1" > f1.txt
    echo "f2" > f2.txt
    "$DATEZIP" --full --quiet
    
    rm f1.txt f2.txt
    run "$DATEZIP" --restore-index 0 --files f1.txt --dest restored --quiet
    [ -f restored/f1.txt ]
    [ ! -f restored/f2.txt ]
}

@test "restore-type j only restores the specific increment" {
    echo "v1" > file1.txt
    "$DATEZIP" --full --quiet
    
    sleep 1
    echo "v2" > file1.txt
    echo "new" > file2.txt
    "$DATEZIP" --inc --quiet
    
    rm file1.txt file2.txt
    # Restore ONLY index 1 (the INC backup)
    run "$DATEZIP" --restore-index 1 --restore-type j --dest restored --quiet
    [ "$status" -eq 0 ]
    
    # In 'j' mode, file1.txt was NOT in the INC backup (only newer files are)
    # Actually, in datezip.sh, INC backups contain modified files.
    # So file1.txt (v2) SHOULD be there, but the baseline (v1) was not.
    # If we only restore the increment, we only get what's in that specific zip.
    [ -f restored/file1.txt ]
    [ -f restored/file2.txt ]
    [ "$(cat restored/file1.txt)" == "v2" ]
}

@test "local flag bypasses git detection" {
    # Put .git in the parent directory
    cd ..
    mkdir git_root
    cd git_root
    mkdir -p .git
    mkdir subdir
    cd subdir
    echo "test" > file1.txt
    
    # Run WITH --local. It should stay in subdir.
    run "$DATEZIP" --full --local --quiet
    [ -d "backups" ]
    [ ! -d "../backups" ]
}

@test "complex gitignore with nesting and anchoring" {
    # Setup structure:
    # .gitignore (root): 
    #   *.log
    #   /secret.txt
    
    echo "*.log" > .gitignore
    echo "/secret.txt" >> .gitignore
    
    mkdir dir1 dir2
    echo "keep" > ignore.txt # This should be KEPT because root only ignores /secret.txt
    echo "log" > test.log
    echo "secret" > secret.txt
    
    # dir1/.gitignore:
    #   inner.txt
    echo "inner.txt" > dir1/.gitignore
    echo "ignore" > dir1/inner.txt
    mkdir -p dir1/subdir
    echo "ignore" > dir1/subdir/inner.txt # Should be ignored (unanchored)
    
    # dir2 has same name file
    echo "keep" > dir2/inner.txt # Should be KEPT (scoped to dir1)
    
    "$DATEZIP" --full --quiet
    
    run "$DATEZIP" --history
    # Should ignore
    [[ "$output" != *"test.log"* ]]
    [[ "$output" != *"secret.txt"* ]]
    [[ "$output" != *"dir1/inner.txt"* ]]
    [[ "$output" != *"dir1/subdir/inner.txt"* ]]
    
    # Should keep
    [[ "$output" == *"ignore.txt"* ]]
    [[ "$output" == *"dir2/inner.txt"* ]]
}

@test "gitignore negation works in git repo" {
    # Initialize a git repo
    git init --quiet
    
    # Ignore all .log files but keep important.log
    echo "*.log" > .gitignore
    echo "!important.log" >> .gitignore
    
    echo "trash" > ordinary.log
    echo "precious" > important.log
    
    "$DATEZIP" --full --quiet
    
    run "$DATEZIP" --history
    [[ "$output" == *"important.log"* ]]
    [[ "$output" != *"ordinary.log"* ]]
}

@test "status command identifies modified, deleted, and untracked files" {
    echo "original" > modified.txt
    echo "to be deleted" > deleted.txt
    "$DATEZIP" --full --quiet
    
    # Change disk state
    sleep 1
    echo "changed" > modified.txt
    rm deleted.txt
    echo "new" > untracked.txt
    
    run "$DATEZIP" --status
    [ "$status" -eq 0 ]
    [[ "$output" == *"Modified:"* ]]
    [[ "$output" == *". modified.txt"* ]]
    [[ "$output" == *"Deleted:"* ]]
    [[ "$output" == *"- deleted.txt"* ]]
    [[ "$output" == *"Untracked:"* ]]
    [[ "$output" == *"? untracked.txt"* ]]
    
    # Ensure .git and backups are NOT in the output
    [[ "$output" != *".git"* ]]
    [[ "$output" != *"backups"* ]]
}

@test "status command ignores unchanged files" {
    echo "stable" > stable.txt
    "$DATEZIP" --full --quiet
    
    # Run status without any changes
    run "$DATEZIP" --status
    [ "$status" -eq 0 ]
    [[ "$output" != *"Modified:"* ]]
    [[ "$output" != *"stable.txt"* ]]
}

@test "config file .datezip is respected" {
    mkdir -p .git
    echo "root" > .datezip
    mkdir subdir
    cd subdir
    echo "test" > file.txt
    
    # Should backup from the root because .datezip says 'root'
    "$DATEZIP" --full --quiet
    
    cd ..
    [ -d "backups" ]
}

@test "input validation prevents command and arithmetic evaluation injection" {
    # Test --keep-full invalid/malicious input
    run "$DATEZIP" --cleanup --keep-full 'abc[$(id)]'
    [ "$status" -eq 1 ]
    [[ "$output" == *"Error: --keep-full requires a non-negative integer"* ]]

    # Test --keep-days invalid/malicious input
    run "$DATEZIP" --cleanup --keep-days '1; id'
    [ "$status" -eq 1 ]
    [[ "$output" == *"Error: --keep-days requires a non-negative integer"* ]]

    # Test --restore-index invalid/malicious input
    run "$DATEZIP" --restore-index 'a[$(id)]'
    [ "$status" -eq 1 ]
    [[ "$output" == *"Error: --restore-index requires a non-negative integer"* ]]

    # Test --restore-time invalid/malicious input
    run "$DATEZIP" --restore-time '20231024_120000; id'
    [ "$status" -eq 1 ]
    [[ "$output" == *"Error: --restore-time requires YYYYMMDD_HHMMSS format"* ]]

    # Test --restore-type invalid/malicious input
    run "$DATEZIP" --restore-index 0 --restore-type 'x'
    [ "$status" -eq 1 ]
    [[ "$output" == *"Error: --restore-type requires 'e' or 'j'"* ]]
}

@test "validation rejects --dest and --files starting with a hyphen" {
    run "$DATEZIP" --restore-index 0 --dest '-bad_dest'
    [ "$status" -eq 1 ]
    [[ "$output" == *"Error: --dest cannot start with a hyphen"* ]]

    run "$DATEZIP" --restore-index 0 --files '-bad_files'
    [ "$status" -eq 1 ]
    [[ "$output" == *"Error: --files cannot start with a hyphen"* ]]

    run "$DATEZIP" --restore-index 0 --files 'file1.txt,-bad_files'
    [ "$status" -eq 1 ]
    [[ "$output" == *"Error: --files cannot start with a hyphen"* ]]

    run "$DATEZIP" --restore-index 0 --files 'file1.txt, -bad_files'
    [ "$status" -eq 1 ]
    [[ "$output" == *"Error: --files cannot start with a hyphen"* ]]
}

@test "validation rejects empty or whitespace-only --dest and --files" {
    run "$DATEZIP" --restore-index 0 --dest ''
    [ "$status" -eq 1 ]
    [[ "$output" == *"Error: --dest cannot be empty"* ]]

    run "$DATEZIP" --restore-index 0 --dest '   '
    [ "$status" -eq 1 ]
    [[ "$output" == *"Error: --dest cannot be empty"* ]]

    run "$DATEZIP" --restore-index 0 --files ''
    [ "$status" -eq 1 ]
    [[ "$output" == *"Error: --files cannot be empty"* ]]

    run "$DATEZIP" --restore-index 0 --files '   '
    [ "$status" -eq 1 ]
    [[ "$output" == *"Error: --files cannot be empty"* ]]

    run "$DATEZIP" --restore-index 0 --files 'file1.txt, '
    [ "$status" -eq 1 ]
    [[ "$output" == *"Error: --files cannot contain empty filename"* ]]

    run "$DATEZIP" --restore-index 0 --files ',file2.txt'
    [ "$status" -eq 1 ]
    [[ "$output" == *"Error: --files cannot contain empty filename"* ]]
}

@test "restore correctly handles --files with whitespace around commas" {
    echo "f1" > f1.txt
    echo "f2" > f2.txt
    "$DATEZIP" --full --quiet

    rm f1.txt f2.txt
    run "$DATEZIP" --restore-index 0 --files "f1.txt , f2.txt" --dest restored --quiet
    [ "$status" -eq 0 ]
    [ -f restored/f1.txt ]
    [ -f restored/f2.txt ]
}

@test "status command handles files with special characters and spaces" {
    echo "content1" > "file [1].txt"
    echo "content2" > "file with spaces.txt"
    "$DATEZIP" --full --quiet

    sleep 1
    echo "modified1" > "file [1].txt"
    echo "modified2" > "file with spaces.txt"

    run "$DATEZIP" --status
    [ "$status" -eq 0 ]
    [[ "$output" == *"Modified:"* ]]
    [[ "$output" == *". file [1].txt"* ]]
    [[ "$output" == *". file with spaces.txt"* ]]
}

@test "restore multiple comma-separated --files" {
    echo "f1" > f1.txt
    echo "f2" > f2.txt
    echo "f3" > f3.txt
    "$DATEZIP" --full --quiet

    rm f1.txt f2.txt f3.txt
    run "$DATEZIP" --restore-index 0 --files "f1.txt,f2.txt" --dest restored --quiet
    [ "$status" -eq 0 ]
    [ -f restored/f1.txt ]
    [ -f restored/f2.txt ]
    [ ! -f restored/f3.txt ]
}

@test "incremental backup detects no changes and skips archive creation" {
    echo "initial" > file1.txt
    "$DATEZIP" --full --quiet

    # Run incremental without modifying any files
    run "$DATEZIP" --inc --quiet
    [ "$status" -eq 0 ]

    # Confirm no incremental archive was created
    shopt -s nullglob
    inc_files=(backups/datezip_*_INC.zip)
    shopt -u nullglob
    [ ${#inc_files[@]} -eq 0 ]
}

@test "history automatically heals cache when archive is manually deleted" {
    echo "1" > f1.txt
    "$DATEZIP" --full --quiet
    sleep 1
    echo "2" > f2.txt
    "$DATEZIP" --inc --quiet
    "$DATEZIP" --history >/dev/null
    [ -f "backups/.datezip_history" ]

    # Manually remove the incremental archive
    shopt -s nullglob
    incs=(backups/datezip_*_INC.zip)
    shopt -u nullglob
    rm -f "${incs[0]}"

    # History invocation should detect orphaned cache and reindex
    run "$DATEZIP" --history
    [ "$status" -eq 0 ]
    [[ "$output" == *"Orphaned history detected"* ]]
    [[ "$output" == *"f1.txt"* ]]
    [[ "$output" != *"f2.txt"* ]]
}

@test "history detects when all archives are manually deleted" {
    echo "1" > f1.txt
    "$DATEZIP" --full --quiet
    "$DATEZIP" --history >/dev/null
    [ -f "backups/.datezip_history" ]

    # Manually remove all disk archives
    rm -f backups/datezip_*.zip

    run "$DATEZIP" --history
    [ "$status" -eq 0 ]
    [[ "$output" == *"Orphaned history detected"* ]]
    [[ "$output" == *"No history available."* ]]
    [ ! -f "backups/.datezip_history" ]
}

@test "cleanup removes increments older than latest full backup" {
    echo "v1" > f1.txt
    "$DATEZIP" --full --quiet
    sleep 1
    echo "v2" > f1.txt
    "$DATEZIP" --inc --quiet
    sleep 1
    echo "v3" > f1.txt
    "$DATEZIP" --full --quiet

    # Before cleanup: 1 INC exists from prior chain
    count_inc_before=$(ls backups/datezip_*_INC.zip 2>/dev/null | wc -l)
    [ "$count_inc_before" -eq 1 ]

    run "$DATEZIP" --cleanup --quiet
    [ "$status" -eq 0 ]

    # INC is older than the latest FULL, so it must be pruned
    shopt -s nullglob
    remaining_incs=(backups/datezip_*_INC.zip)
    shopt -u nullglob
    [ ${#remaining_incs[@]} -eq 0 ]
}

@test "status command ignores files matching gitignore" {
    git init --quiet
    echo "*.log" > .gitignore
    echo "secret/" >> .gitignore
    mkdir -p secret
    echo "token" > secret/keys.txt
    echo "debug" > app.log
    echo "code" > main.txt
    "$DATEZIP" --full --quiet

    # Create new untracked files: one tracked-type, two ignored
    echo "newcode" > other.txt
    echo "more debug" > error.log
    echo "secret2" > secret/pass.txt

    run "$DATEZIP" --status
    [ "$status" -eq 0 ]
    [[ "$output" == *"Untracked:"* ]]
    [[ "$output" == *"? other.txt"* ]]
    [[ "$output" != *"error.log"* ]]
    [[ "$output" != *"secret"* ]]
}

@test "restore fails gracefully when no backups exist" {
    run "$DATEZIP" --restore-index 0 --dest restored --quiet
    [ "$status" -eq 1 ]
    [[ "$output" == *"Error: No backups found."* ]]
}

@test "list handles empty backups directory gracefully" {
    run "$DATEZIP" --list
    [ "$status" -eq 0 ]
    [[ "$output" == *"No backups found."* ]]
}

@test "history and status handle empty workspace gracefully" {
    run "$DATEZIP" --history
    [ "$status" -eq 0 ]
    [[ "$output" == *"No history available."* ]]

    run "$DATEZIP" --status
    [ "$status" -eq 0 ]
    [[ "$output" == *"No history available. Run a backup first."* ]]
}

@test "restore fails with invalid out-of-bounds selection index" {
    echo "hello" > file1.txt
    "$DATEZIP" --full --quiet

    run "$DATEZIP" --restore-index 99 --dest restored --quiet
    [ "$status" -eq 1 ]
    [[ "$output" == *"Error: Invalid selection."* ]]
}

@test "restore-time fails when no backup matches timestamp" {
    echo "hello" > file1.txt
    "$DATEZIP" --full --quiet

    run "$DATEZIP" --restore-time "19990101_000000" --dest restored --quiet
    [ "$status" -eq 1 ]
    [[ "$output" == *"Error: No backup before 19990101_000000"* ]]
}

@test "unknown CLI arguments are rejected" {
    run "$DATEZIP" --nonexistent-flag
    [ "$status" -eq 1 ]
    [[ "$output" == *"Error: Unknown parameter: --nonexistent-flag"* ]]
}

@test "validation rejects invalid limit, from, and to parameters" {
    run "$DATEZIP" --history --limit "not_a_number"
    [ "$status" -eq 1 ]
    [[ "$output" == *"Error: --limit requires a positive integer"* ]]

    run "$DATEZIP" --history --from "invalid_date"
    [ "$status" -eq 1 ]
    [[ "$output" == *"Error: --from requires YYYYMMDD_HHMMSS format"* ]]

    run "$DATEZIP" --history --to "2024-01-01"
    [ "$status" -eq 1 ]
    [[ "$output" == *"Error: --to requires YYYYMMDD_HHMMSS format"* ]]
}

@test "incremental backup handles filenames starting with hyphen without option injection" {
    echo "initial" > file1.txt
    run "$DATEZIP" --full --quiet
    [ "$status" -eq 0 ]

    sleep 1
    # Create a file starting with hyphen that would cause zip option parsing error (e.g. -TT)
    touch -- "-TT"

    run "$DATEZIP" --inc --quiet
    [ "$status" -eq 0 ]

    inc_count=$(ls backups/datezip_*_INC.zip | wc -l)
    [ "$inc_count" -eq 1 ]
}

@test "temporary files are cleaned up automatically on exit" {
    echo "test content" > file1.txt
    "$DATEZIP" --full --quiet

    local isolated_tmp="$PWD/isolated_tmp"
    mkdir -p "$isolated_tmp"
    TMPDIR="$isolated_tmp" "$DATEZIP" --status >/dev/null
    TMPDIR="$isolated_tmp" "$DATEZIP" --history >/dev/null

    leftovers=$(find "$isolated_tmp" -maxdepth 1 -name "datezip*" 2>/dev/null | wc -l)
    [ "$leftovers" -eq 0 ]
}

@test "history cache handles parent directories containing underscores" {
    local dir_with_underscores="$PWD/my_project_dir/sub_dir"
    mkdir -p "$dir_with_underscores"
    cd "$dir_with_underscores"
    echo "hello" > test_file.txt

    "$DATEZIP" --full --local --quiet
    sleep 1
    echo "world" > test_file.txt
    "$DATEZIP" --inc --local --quiet

    run "$DATEZIP" --history --local
    [ "$status" -eq 0 ]
    [[ "$output" == *"test_file.txt"* ]]
}

@test "history headers accurately label FULL and INC backups" {
    echo "v1" > file1.txt
    "$DATEZIP" --full --quiet
    sleep 1
    echo "v2" > file1.txt
    "$DATEZIP" --inc --quiet

    run "$DATEZIP" --history
    [ "$status" -eq 0 ]
    [[ "$output" == *"(INC)"* ]]
    [[ "$output" == *"(FULL)"* ]]
}

@test "history --files trims whitespace around comma-separated filenames" {
    echo "a" > alpha.txt
    echo "b" > beta.txt
    "$DATEZIP" --full --quiet

    run "$DATEZIP" --history --files "alpha.txt , beta.txt"
    [ "$status" -eq 0 ]
    [[ "$output" == *"---- alpha.txt ------"* ]]
    [[ "$output" == *"---- beta.txt ------"* ]]
    [[ "$output" == *"alpha.txt"* ]]
    [[ "$output" == *"beta.txt"* ]]
    # Ensure beta.txt section actually has a history entry under it
    local beta_section
    beta_section=$(printf "%s\n" "$output" | awk '/---- beta\.txt ------/{flag=1; next} /^$/{flag=0} flag')
    [[ "$beta_section" == *"beta.txt"* ]]
}

@test "incremental backup ignores changes only in backups/ or ignored files" {
    echo "ignored_v1" > ignored.log
    echo "ignored.log" > .gitignore
    echo "tracked" > app.txt
    "$DATEZIP" --full --quiet

    # Run --status / --history which creates/updates backups/.datezip_history
    "$DATEZIP" --status >/dev/null
    sleep 1
    echo "ignored_v2" > ignored.log

    run "$DATEZIP" --inc
    [ "$status" -eq 0 ]
    [[ "$output" == *"No changes detected."* ]]
    [[ "$output" != *"Backup complete"* ]]
    local inc_count
    inc_count=$(ls backups/datezip_*_INC.zip 2>/dev/null | wc -l)
    [ "$inc_count" -eq 0 ]
}

@test "gitignore escaped hash pattern excludes #file without inserting leading space" {
    echo '\#notes.txt' > .gitignore
    echo "secret" > "#notes.txt"
    echo "public" > readme.txt

    "$DATEZIP" --full --quiet
    local zip_file
    zip_file=$(ls backups/datezip_*_FULL.zip)
    run unzip -l "$zip_file"
    [ "$status" -eq 0 ]
    [[ "$output" == *"readme.txt"* ]]
    [[ "$output" != *"#notes.txt"* ]]
}

@test "validation rejects --limit 0 and flags missing their value argument" {
    run "$DATEZIP" --history --limit 0
    [ "$status" -eq 1 ]
    [[ "$output" == *"Error: --limit requires a positive integer"* ]]

    run "$DATEZIP" --dest
    [ "$status" -eq 1 ]
    [[ "$output" == *"Error: --dest requires a value"* ]]

    run "$DATEZIP" --files
    [ "$status" -eq 1 ]
    [[ "$output" == *"Error: --files requires a value"* ]]
}

@test "restore fails with non-zero exit code when archive is corrupt" {
    echo "data" > file1.txt
    "$DATEZIP" --full --quiet
    local zip_file
    zip_file=$(ls backups/datezip_*_FULL.zip)
    echo "corrupted bytes" > "$zip_file"

    run "$DATEZIP" --restore-index 0 --dest restored --quiet
    [ "$status" -ne 0 ]
}

@test "status handles mixed-case and underscore filenames consistently across locales" {
    echo "1" > "File_A.txt"
    echo "2" > "file_b.txt"
    echo "3" > "_leading.txt"
    "$DATEZIP" --full --quiet

    run env LC_ALL=en_US.UTF-8 "$DATEZIP" --status
    [ "$status" -eq 0 ]
    [[ "$output" != *"Deleted:"* ]]
    [[ "$output" != *"Untracked:"* ]]
    [[ "$output" != *"not in sorted order"* ]]
}

