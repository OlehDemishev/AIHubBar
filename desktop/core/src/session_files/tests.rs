use super::*;

/// A project folder and a "home" that is not above it.
fn project(name: &str) -> (PathBuf, PathBuf) {
    let base = std::env::temp_dir().join(format!("session-files-{name}-{}", std::process::id()));
    let _ = std::fs::remove_dir_all(&base);
    let (folder, home) = (base.join("project"), base.join("home"));
    std::fs::create_dir_all(folder.join("src")).unwrap();
    std::fs::create_dir_all(folder.join(".git")).unwrap();
    std::fs::create_dir_all(&home).unwrap();
    std::fs::write(folder.join("src").join("main.rs"), "fn main() {}\n").unwrap();
    std::fs::write(folder.join(".env"), "KEY=secret\n").unwrap();
    std::fs::write(folder.join(".git").join("config"), "[core]\n").unwrap();
    std::fs::write(folder.join("README.md"), "# Проект\n").unwrap();
    (folder, home)
}

#[test]
fn paths_stay_inside_the_folder_and_away_from_secrets() {
    let (folder, home) = project("paths");
    assert!(resolve("src/main.rs", &folder, &home).unwrap().ends_with(Path::new("src").join("main.rs")));
    assert!(resolve("src/new.rs", &folder, &home).is_ok(), "a file that doesn't exist yet");
    for refused in ["../home", "src/../../home", ".git/config", ".GIT/config", ".env", "keys/server.pem", "src\\main.rs", "/etc/passwd"] {
        assert_eq!(resolve(refused, &folder, &home), Err(Refusal::NotAllowed), "{refused}");
    }
    assert_eq!(resolve("missing/new.rs", &folder, &home), Err(Refusal::NotFound));
    // The home folder itself and a folder above it show nothing.
    assert_eq!(resolve("", &home, &home), Err(Refusal::NotAllowed));
    assert_eq!(resolve("", folder.parent().unwrap(), &folder), Err(Refusal::NotAllowed));
    let _ = std::fs::remove_dir_all(folder.parent().unwrap());
}

#[cfg(windows)]
#[test]
fn names_windows_reads_as_others_are_refused() {
    let (folder, home) = project("windows");
    for refused in [".git.", ".git ", ".env.", "README.md:hidden", "CON", "nul.txt", "COM1", "lpt9.log", "a?b"] {
        assert_eq!(resolve(refused, &folder, &home), Err(Refusal::NotAllowed), "{refused}");
    }
    assert!(resolve("console.txt", &folder, &home).is_ok());
    assert!(resolve("COM10", &folder, &home).is_ok());
    let _ = std::fs::remove_dir_all(folder.parent().unwrap());
}

#[test]
fn a_folder_lists_folders_first_without_git_and_secrets() {
    let (folder, home) = project("list");
    let (entries, more) = list("", &folder, &home, None).unwrap();
    assert_eq!(entries.iter().map(|e| (e.name.as_str(), e.kind)).collect::<Vec<_>>(), [("src", "dir"), ("README.md", "file")]);
    assert_eq!(entries[1].size, Some("# Проект\n".len() as u64));
    assert!(entries[1].modified.is_some());
    assert!(!more);
    assert_eq!(list("", &folder, &home, Some("src")).unwrap().0.iter().map(|e| e.name.as_str()).collect::<Vec<_>>(), ["README.md"]);
    assert_eq!(list("README.md", &folder, &home, None), Err(Refusal::Invalid));
    let _ = std::fs::remove_dir_all(folder.parent().unwrap());
}

#[test]
fn a_file_is_read_in_pages_on_characters() {
    let text = "я".repeat(30_000); // 60 000 bytes
    let first = page(text.as_bytes(), 0).unwrap();
    let shown = first.text.clone().unwrap();
    assert!(first.more && first.editable && shown.len() <= FILE_PAGE_TEXT && shown.len() % 2 == 0);
    let second = page(text.as_bytes(), shown.len()).unwrap();
    assert_eq!(shown.len() + second.text.unwrap().len(), text.len());
    assert!(!second.more);
    assert_eq!(page(text.as_bytes(), 1), Err(Refusal::Invalid), "in the middle of a character");
    let binary = page(&[0x89, b'P', b'N', b'G', 0, 1], 0).unwrap();
    assert_eq!((binary.text, binary.editable, binary.size), (None, false, 6));
    // Escapes make a page smaller, so the frame still fits.
    let quotes = "\"".repeat(40_000);
    assert!(encoded_len(&page(quotes.as_bytes(), 0).unwrap().text.unwrap()) <= PAGE_ENCODED);
}

#[test]
fn a_write_applies_edits_to_its_version_only() {
    let (folder, home) = project("write");
    let page = read("README.md", &folder, &home, 0).unwrap();
    let edit = vec![(2, 14, "Project".to_owned())]; // «Проект» is 12 bytes
    assert_eq!(write("README.md", &folder, &home, Some(&"0".repeat(64)), &edit), Err(Refusal::Changed));
    let new_version = write("README.md", &folder, &home, Some(&page.version), &edit).unwrap();
    assert_eq!(std::fs::read_to_string(folder.join("README.md")).unwrap(), "# Project\n");
    assert_eq!(new_version, version(b"# Project\n"));
    assert_eq!(write("README.md", &folder, &home, Some(&page.version), &edit), Err(Refusal::Changed), "the old version again");
    // A new file: no version, and refused once it exists.
    let add = vec![(0, 0, "notes\r\n".to_owned())];
    assert!(write("src/notes.txt", &folder, &home, None, &add).is_ok());
    assert_eq!(std::fs::read(folder.join("src").join("notes.txt")).unwrap(), b"notes\r\n");
    assert_eq!(write("src/notes.txt", &folder, &home, None, &add), Err(Refusal::Changed));
    assert_eq!(write(".env", &folder, &home, None, &add), Err(Refusal::NotAllowed));
    assert!(std::fs::read_dir(folder.join("src")).unwrap().flatten().all(|e| !e.file_name().to_string_lossy().contains("aihubbar-write")), "nothing left aside");
    let _ = std::fs::remove_dir_all(folder.parent().unwrap());
}

#[test]
fn edits_are_ascending_inside_and_on_characters() {
    let data = "aяb".as_bytes(); // a, я (2 bytes), b
    assert_eq!(applied(&[(0, 1, "A".into()), (3, 4, "B".into())], data).unwrap(), "AяB".as_bytes());
    assert_eq!(applied(&[(3, 4, "B".into()), (0, 1, "A".into())], data), Err(Refusal::Invalid), "not ascending");
    assert_eq!(applied(&[(2, 2, "x".into())], data), Err(Refusal::Invalid), "inside я");
    assert_eq!(applied(&[(0, 9, "x".into())], data), Err(Refusal::Invalid), "past the end");
}

#[test]
fn gits_lists_are_joined_by_path() {
    let names = "M\0src/main.rs\0R087\0old.txt\0new.txt\0A\0logo.png\0D\0gone.md\0";
    let numstat = "3\t1\tsrc/main.rs\0" .to_owned() + "2\t2\t\0old.txt\0new.txt\0-\t-\tlogo.png\0" + "0\t4\tgone.md\0";
    let changes = changes_of(names, &numstat);
    let line = |c: &Change| format!("{} {} {:?} {:?} {:?}", c.status, c.path, c.from, c.added, c.removed);
    assert_eq!(
        changes.iter().map(line).collect::<Vec<_>>(),
        [
            "modified src/main.rs None Some(3) Some(1)",
            "renamed new.txt Some(\"old.txt\") Some(2) Some(2)",
            "added logo.png None None None",
            "deleted gone.md None Some(0) Some(4)",
        ]
    );
    let out = diff_list_out("s1", &changes).text();
    assert!(out.contains(r#"{"path":"logo.png","status":"added","binary":true}"#), "{out}");
    assert!(out.contains(r#""from":"old.txt""#));
}

/// A real repository: a committed file changed by the session and a new one, as `session.diff` lists and shows them.
#[test]
fn a_sessions_changes_and_a_files_diff_come_from_git() {
    let Some(git) = crate::command::find("git") else { return };
    let (folder, home) = project("git");
    std::fs::remove_dir_all(folder.join(".git")).unwrap();
    let run = |args: &[&str]| assert!(session_changes::git(&git, &folder, args, 20).is_some(), "{args:?}");
    run(&["init", "-q"]);
    run(&["-c", "user.name=t", "-c", "user.email=t@t", "add", "src/main.rs", "README.md"]);
    run(&["-c", "user.name=t", "-c", "user.email=t@t", "commit", "-q", "-m", "start"]);
    std::fs::write(folder.join("src").join("main.rs"), "fn main() {\n    println!(\"hi\");\n}\n").unwrap();
    std::fs::write(folder.join("todo.txt"), "one\ntwo\n").unwrap();
    let changes = changes(&folder, None).unwrap();
    let line = |c: &Change| format!("{} {} {:?} {:?}", c.status, c.path, c.added, c.removed);
    assert_eq!(changes.iter().map(line).collect::<Vec<_>>(), ["modified src/main.rs Some(3) Some(1)", "added todo.txt Some(2) Some(0)"]);
    let (text, cut) = diff("src/main.rs", &folder, &home, None).unwrap();
    assert!(text.starts_with("@@") && text.contains("+    println!(\"hi\");") && !cut, "{text}");
    assert_eq!(diff("todo.txt", &folder, &home, None).unwrap().0, "@@ -0,0 +1,2 @@\n+one\n+two\n");
    assert_eq!(diff("README.md", &folder, &home, None), Err(Refusal::NotFound), "not changed");
    let _ = std::fs::remove_dir_all(folder.parent().unwrap());
}
