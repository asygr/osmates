use std::ffi::{CStr, CString};
use std::fs::{File, Metadata};
use std::io;
use std::os::fd::{AsRawFd, FromRawFd, IntoRawFd};
use std::os::unix::ffi::OsStrExt;
use std::os::unix::fs::MetadataExt;
use std::path::{Component, Path, PathBuf};

use super::{Entry, Failure, Folder as Named, Kind, Opened, Read, Refusal};
use crate::users::Account;

const READ: u32 = 4;
const WRITE: u32 = 2;
const SEARCH: u32 = 1;

pub struct Home {
    account: Account,
    groups: Vec<libc::gid_t>,
    root: PathBuf,
    directory: File,
}

pub struct Folder<'home> {
    home: &'home Home,
    directory: File,
}

pub fn is_loop(error: &io::Error) -> bool {
    error.raw_os_error() == Some(libc::ELOOP)
}

pub fn is_component(_name: &str) -> bool {
    true
}

pub fn is_name(_name: &str) -> bool {
    true
}

impl Home {
    pub fn open(user: &str) -> Result<Home, Failure> {
        let account = Account::named(user)?.ok_or(Refusal::NotSignedIn)?;
        Home::of(account)
    }

    fn of(account: Account) -> Result<Home, Failure> {
        let root = std::fs::canonicalize(&account.home)?;
        // An account without a home folder has the root folder there, which is everything.
        if root.parent().is_none() {
            return Err(Refusal::NoSuchFile.into());
        }
        Ok(Home {
            groups: account.groups()?,
            directory: File::open(&root)?,
            account,
            root,
        })
    }

    pub fn root(&self) -> &Path {
        &self.root
    }

    pub fn base(&self, folder: Named) -> Result<PathBuf, Failure> {
        let name = match folder {
            Named::Home => return Ok(self.root.clone()),
            Named::Downloads => "Downloads",
            Named::Desktop => "Desktop",
            Named::Documents => "Documents",
        };
        #[cfg(target_os = "linux")]
        if let Some(path) = self.configured(folder) {
            return Ok(path);
        }
        Ok(self.root.join(name))
    }

    // The desktop's own names for these folders, which follow its language (xdg-user-dirs).
    #[cfg(target_os = "linux")]
    fn configured(&self, folder: Named) -> Option<PathBuf> {
        use std::io::Read as _;
        let path = std::fs::canonicalize(self.root.join(".config/user-dirs.dirs")).ok()?;
        let (file, _) = self.file(&path).ok()?;
        let mut text = String::new();
        file.take(64 * 1024).read_to_string(&mut text).ok()?;
        user_folder(&text, folder, &self.root)
    }

    // Whether the account itself may do this: the agent is root, and a link or a mode must not lend it that.
    fn allows(&self, metadata: &Metadata, access: u32) -> bool {
        let bits = if self.account.uid == 0 {
            return true;
        } else if metadata.uid() == self.account.uid {
            metadata.mode() >> 6
        } else if self.groups.contains(&metadata.gid()) {
            metadata.mode() >> 3
        } else {
            metadata.mode()
        };
        bits & access == access
    }

    fn require(&self, file: &File, access: u32) -> Result<Metadata, Failure> {
        let metadata = file.metadata()?;
        if !self.allows(&metadata, access) {
            return Err(Refusal::Denied.into());
        }
        Ok(metadata)
    }

    // One name after the other from the home folder, following no link: `path` had none when it was resolved, so one
    // now was put there since.
    fn walk(&self, path: &Path, flags: libc::c_int) -> Result<File, Failure> {
        let below = path
            .strip_prefix(&self.root)
            .map_err(|_| Refusal::OutsideHome)?;
        let mut current = self.directory.try_clone()?;
        let mut names = below.components().peekable();
        while let Some(component) = names.next() {
            let Component::Normal(name) = component else {
                return Err(Refusal::OutsideHome.into());
            };
            self.require(&current, SEARCH)?;
            let name = c_name(name.as_bytes())?;
            let flags = if names.peek().is_some() {
                libc::O_RDONLY | libc::O_DIRECTORY
            } else {
                flags
            };
            current = open_at(&current, &name, flags, 0)?;
        }
        Ok(current)
    }

    pub fn list(&self, path: &Path) -> Result<Vec<Entry>, Failure> {
        let directory = self.walk(path, libc::O_RDONLY | libc::O_DIRECTORY)?;
        self.require(&directory, READ | SEARCH)?;
        let mut entries = Vec::new();
        for name in names(&directory)? {
            // What a file manager hides is left out.
            if name.to_bytes().starts_with(b".") {
                continue;
            }
            let Ok(text) = name.to_str() else { continue };
            let Ok(status) = status_at(&directory, &name) else {
                continue;
            };
            #[cfg(target_os = "macos")]
            if status.st_flags & libc::UF_HIDDEN != 0 {
                continue;
            }
            let entry = |kind, size: Option<u64>, modified| Entry {
                name: text.to_string(),
                kind,
                size,
                modified,
            };
            let modified = Some(status.st_mtime * 1000 + status.st_mtime_nsec / 1_000_000);
            entries.push(match status.st_mode & libc::S_IFMT {
                libc::S_IFDIR => entry(Kind::Folder, None, modified),
                libc::S_IFREG => entry(Kind::File, Some(status.st_size as u64), modified),
                libc::S_IFLNK => match super::target(&self.root, &path.join(text)) {
                    Some((kind, metadata)) => entry(
                        kind,
                        (kind == Kind::File).then_some(metadata.len()),
                        super::milliseconds(&metadata),
                    ),
                    None => entry(Kind::Link, None, modified),
                },
                // A socket, a pipe or a device.
                _ => continue,
            });
        }
        Ok(entries)
    }

    pub fn file(&self, path: &Path) -> Result<Opened, Failure> {
        // A pipe without a writer would hold the open.
        let file = self.walk(path, libc::O_RDONLY | libc::O_NONBLOCK)?;
        let metadata = self.require(&file, READ)?;
        if metadata.is_dir() {
            return Err(Refusal::NoSuchFile.into());
        }
        if !metadata.is_file() {
            return Err(Refusal::Denied.into());
        }
        let read = Read {
            size: metadata.len(),
            version: format!(
                "{:x}-{:x}-{:x}-{:x}",
                metadata.ino(),
                metadata.len(),
                metadata.mtime(),
                metadata.mtime_nsec()
            ),
        };
        Ok((file, read))
    }

    pub fn folder(&self, path: &Path) -> Result<Folder<'_>, Failure> {
        let directory = self.walk(path, libc::O_RDONLY | libc::O_DIRECTORY)?;
        self.require(&directory, WRITE | SEARCH)?;
        Ok(Folder {
            home: self,
            directory,
        })
    }
}

impl Folder<'_> {
    pub fn available(&self) -> u64 {
        // SAFETY: `statvfs` is plain data, which the call fills in for an open descriptor.
        let mut status: libc::statvfs = unsafe { std::mem::zeroed() };
        // SAFETY: as above.
        if unsafe { libc::fstatvfs(self.directory.as_raw_fd(), &mut status) } != 0 {
            return u64::MAX;
        }
        // The fields are narrower on some of the systems.
        #[allow(clippy::unnecessary_cast)]
        (status.f_bavail as u64).saturating_mul(status.f_frsize as u64)
    }

    pub fn create(&self, part: &str) -> Result<File, Failure> {
        let name = c_name(part.as_bytes())?;
        let file = open_at(
            &self.directory,
            &name,
            libc::O_WRONLY | libc::O_CREAT | libc::O_EXCL,
            0o600,
        )?;
        let owner = &self.home.account;
        // SAFETY: `file` is an open descriptor.
        if unsafe { libc::fchown(file.as_raw_fd(), owner.uid, owner.gid) } != 0 {
            let error = io::Error::last_os_error();
            self.remove(part)?;
            return Err(error.into());
        }
        Ok(file)
    }

    pub fn open(&self, part: &str) -> Result<File, Failure> {
        let file = open_at(
            &self.directory,
            &c_name(part.as_bytes())?,
            libc::O_WRONLY | libc::O_NONBLOCK,
            0,
        )?;
        let metadata = file.metadata()?;
        // A hard link the account put in the part's place leads to another file.
        if !metadata.is_file() || metadata.nlink() != 1 || metadata.uid() != self.home.account.uid {
            return Err(Refusal::Denied.into());
        }
        Ok(file)
    }

    // The part as a file of the account's. Its size and date.
    pub fn settle(&self, part: &str) -> Result<(u64, i64), Failure> {
        let file = self.open(part)?;
        // SAFETY: `file` is an open descriptor.
        if unsafe { libc::fchmod(file.as_raw_fd(), 0o644) } != 0 {
            return Err(io::Error::last_os_error().into());
        }
        file.sync_all()?;
        let metadata = file.metadata()?;
        Ok((
            metadata.len(),
            super::milliseconds(&metadata).unwrap_or_default(),
        ))
    }

    // False when the name is taken.
    pub fn publish(&self, part: &str, name: &str) -> Result<bool, Failure> {
        let (part, name) = (c_name(part.as_bytes())?, c_name(name.as_bytes())?);
        match rename_new(&self.directory, &part, &name) {
            Ok(()) => Ok(true),
            Err(error) if error.kind() == io::ErrorKind::AlreadyExists => Ok(false),
            Err(error) => Err(error.into()),
        }
    }

    pub fn remove(&self, part: &str) -> Result<(), Failure> {
        let name = c_name(part.as_bytes())?;
        // SAFETY: the descriptor is open and the name is NUL-terminated.
        if unsafe { libc::unlinkat(self.directory.as_raw_fd(), name.as_ptr(), 0) } != 0 {
            return Err(io::Error::last_os_error().into());
        }
        Ok(())
    }

    pub fn sweep(&self, prefix: &str, age: std::time::Duration) {
        let Ok(names) = names(&self.directory) else {
            return;
        };
        let now = std::time::SystemTime::now()
            .duration_since(std::time::UNIX_EPOCH)
            .unwrap_or_default();
        for name in names {
            let Some(name) = name
                .to_str()
                .ok()
                .filter(|name| name.starts_with(prefix))
                .and_then(|name| c_name(name.as_bytes()).ok())
            else {
                continue;
            };
            let Ok(status) = status_at(&self.directory, &name) else {
                continue;
            };
            if status.st_uid == self.home.account.uid
                && now.as_secs() as i64 - status.st_mtime > age.as_secs() as i64
            {
                // SAFETY: as in `remove`.
                unsafe { libc::unlinkat(self.directory.as_raw_fd(), name.as_ptr(), 0) };
            }
        }
    }
}

fn c_name(name: &[u8]) -> Result<CString, Failure> {
    CString::new(name).map_err(|_| Refusal::NoSuchFile.into())
}

fn open_at(directory: &File, name: &CStr, flags: libc::c_int, mode: u32) -> io::Result<File> {
    loop {
        // SAFETY: the descriptor is open and the name is NUL-terminated; the new descriptor is owned below.
        let file = unsafe {
            libc::openat(
                directory.as_raw_fd(),
                name.as_ptr(),
                flags | libc::O_NOFOLLOW | libc::O_CLOEXEC,
                mode as libc::c_uint,
            )
        };
        if file >= 0 {
            // SAFETY: `openat` made it.
            return Ok(unsafe { File::from_raw_fd(file) });
        }
        let error = io::Error::last_os_error();
        if error.kind() != io::ErrorKind::Interrupted {
            return Err(error);
        }
    }
}

fn status_at(directory: &File, name: &CStr) -> io::Result<libc::stat> {
    // SAFETY: `stat` is plain data, which the call fills in.
    let mut status: libc::stat = unsafe { std::mem::zeroed() };
    // SAFETY: the descriptor is open and the name is NUL-terminated.
    if unsafe {
        libc::fstatat(
            directory.as_raw_fd(),
            name.as_ptr(),
            &mut status,
            libc::AT_SYMLINK_NOFOLLOW,
        )
    } != 0
    {
        return Err(io::Error::last_os_error());
    }
    Ok(status)
}

fn names(directory: &File) -> io::Result<Vec<CString>> {
    // Its own open file: a copy of the descriptor would share how far the folder was read.
    let own = open_at(directory, c".", libc::O_RDONLY | libc::O_DIRECTORY, 0)?.into_raw_fd();
    // SAFETY: the stream takes the descriptor, and `closedir` closes both.
    let stream = unsafe { libc::fdopendir(own) };
    if stream.is_null() {
        let error = io::Error::last_os_error();
        // SAFETY: no stream took it.
        unsafe { libc::close(own) };
        return Err(error);
    }
    let mut names = Vec::new();
    loop {
        // SAFETY: the stream is open, and this thread alone reads it; the entry is copied before the next call.
        let entry = unsafe { libc::readdir(stream) };
        if entry.is_null() {
            break;
        }
        // SAFETY: an entry's name is NUL-terminated.
        let name = unsafe { CStr::from_ptr((*entry).d_name.as_ptr()) };
        if name != c"." && name != c".." {
            names.push(name.to_owned());
        }
    }
    // SAFETY: the stream is open and closed once.
    unsafe { libc::closedir(stream) };
    Ok(names)
}

#[cfg(target_os = "macos")]
fn rename_new(directory: &File, from: &CStr, to: &CStr) -> io::Result<()> {
    let folder = directory.as_raw_fd();
    // SAFETY: the descriptor is open and the names are NUL-terminated.
    let result = unsafe {
        libc::renameatx_np(
            folder,
            from.as_ptr(),
            folder,
            to.as_ptr(),
            libc::RENAME_EXCL,
        )
    };
    if result != 0 {
        return Err(io::Error::last_os_error());
    }
    Ok(())
}

// Through a hard link where the file system can't rename without replacing.
#[cfg(target_os = "linux")]
fn rename_new(directory: &File, from: &CStr, to: &CStr) -> io::Result<()> {
    let folder = directory.as_raw_fd();
    // SAFETY: the descriptor is open and the names are NUL-terminated.
    let result = unsafe {
        libc::syscall(
            libc::SYS_renameat2,
            folder,
            from.as_ptr(),
            folder,
            to.as_ptr(),
            libc::RENAME_NOREPLACE,
        )
    };
    if result == 0 {
        return Ok(());
    }
    let error = io::Error::last_os_error();
    if !matches!(error.raw_os_error(), Some(libc::EINVAL | libc::ENOSYS)) {
        return Err(error);
    }
    // SAFETY: as above.
    if unsafe { libc::linkat(folder, from.as_ptr(), folder, to.as_ptr(), 0) } != 0 {
        return Err(io::Error::last_os_error());
    }
    // SAFETY: as above.
    unsafe { libc::unlinkat(folder, from.as_ptr(), 0) };
    Ok(())
}

// A line as XDG_DOWNLOAD_DIR="$HOME/Téléchargements". One that is the home folder itself stands for none.
#[cfg(any(target_os = "linux", test))]
fn user_folder(text: &str, folder: Named, root: &Path) -> Option<PathBuf> {
    let name = match folder {
        Named::Downloads => "XDG_DOWNLOAD_DIR=\"",
        Named::Desktop => "XDG_DESKTOP_DIR=\"",
        Named::Documents => "XDG_DOCUMENTS_DIR=\"",
        Named::Home => return None,
    };
    let value = text
        .lines()
        .filter_map(|line| line.trim().strip_prefix(name)?.strip_suffix('"'))
        .next_back()?;
    let mut plain = String::new();
    let mut characters = value.chars();
    while let Some(character) = characters.next() {
        plain.extend(if character == '\\' {
            characters.next()
        } else {
            Some(character)
        });
    }
    let path = match plain.strip_prefix("$HOME") {
        Some(rest) => root.join(rest.trim_start_matches('/')),
        None if plain.starts_with('/') => PathBuf::from(plain),
        None => return None,
    };
    (path.components().ne(root.components())).then_some(path)
}

#[cfg(test)]
mod tests {
    use super::super::*;
    use super::*;
    use std::fs;
    use std::os::unix::fs::{PermissionsExt, symlink};

    struct Fixture {
        folder: PathBuf,
        home: Home,
    }

    impl Fixture {
        fn new(name: &str) -> Fixture {
            let folder =
                std::env::temp_dir().join(format!("osmates-home-{name}-{}", std::process::id()));
            let _ = fs::remove_dir_all(&folder);
            fs::create_dir_all(folder.join("home/Downloads")).unwrap();
            fs::write(folder.join("secret"), "outside").unwrap();
            let mut account = Account::current().unwrap();
            account.home = folder.join("home").to_str().unwrap().to_string();
            Fixture {
                home: Home::of(account).unwrap(),
                folder,
            }
        }

        fn path(&self, path: &str) -> PathBuf {
            self.folder.join("home").join(path)
        }

        fn resolve(&self, folder: Named, path: &str) -> Result<PathBuf, Failure> {
            resolve(
                &self.home,
                &Place {
                    user: String::new(),
                    folder,
                    path: path.to_string(),
                },
            )
        }

        fn refusal<T>(&self, result: Result<T, Failure>) -> Refusal {
            match result {
                Err(Failure::Refused(refusal)) => refusal,
                Err(Failure::Error(error)) => panic!("{error:?}"),
                Ok(_) => panic!("not refused"),
            }
        }

        fn list(&self, path: &str) -> Vec<Entry> {
            self.home
                .list(&self.resolve(Named::Home, path).unwrap())
                .unwrap()
        }
    }

    impl Drop for Fixture {
        fn drop(&mut self) {
            let _ = fs::remove_dir_all(&self.folder);
        }
    }

    #[test]
    fn nothing_leads_out_of_the_home_folder() {
        let fixture = Fixture::new("outside");
        symlink("../secret", fixture.path("out")).unwrap();
        symlink(&fixture.folder, fixture.path("up")).unwrap();
        for path in [
            "../secret",
            "out",
            "up/secret",
            "up",
            "Downloads/../../secret",
        ] {
            assert_eq!(
                fixture.refusal(fixture.resolve(Named::Home, path)),
                Refusal::OutsideHome,
                "{path}"
            );
        }
        // An absolute path is one from the folder.
        assert_eq!(
            fixture.refusal(fixture.resolve(Named::Home, "/etc/passwd")),
            Refusal::NoSuchFile
        );
        assert!(fixture.resolve(Named::Home, "Downloads/..").is_ok());
    }

    #[test]
    fn a_link_put_there_after_the_check_is_not_followed() {
        let fixture = Fixture::new("race");
        fs::write(fixture.path("Downloads/note"), "mine").unwrap();
        let resolved = fixture.resolve(Named::Downloads, "note").unwrap();
        fs::remove_file(fixture.path("Downloads/note")).unwrap();
        symlink("../../secret", fixture.path("Downloads/note")).unwrap();
        assert_eq!(
            fixture.refusal(fixture.home.file(&resolved)),
            Refusal::OutsideHome
        );
        fs::rename(fixture.path("Downloads"), fixture.path("Moved")).unwrap();
        symlink(&fixture.folder, fixture.path("Downloads")).unwrap();
        assert!(matches!(
            fixture.refusal(fixture.home.file(&resolved)),
            Refusal::OutsideHome | Refusal::NoSuchFile
        ));
    }

    #[test]
    fn a_list_says_what_links_lead_to() {
        let fixture = Fixture::new("list");
        fs::write(fixture.path("a.txt"), "four").unwrap();
        fs::write(fixture.path(".hidden"), "").unwrap();
        symlink("a.txt", fixture.path("b.txt")).unwrap();
        symlink("Downloads", fixture.path("loads")).unwrap();
        symlink("../secret", fixture.path("out")).unwrap();
        symlink("nothing", fixture.path("broken")).unwrap();
        let mut entries = fixture.list("");
        entries.sort_by(|a, b| a.name.cmp(&b.name));
        let kinds: Vec<_> = entries
            .iter()
            .map(|entry| (entry.name.as_str(), entry.kind, entry.size))
            .collect();
        assert_eq!(
            kinds,
            [
                ("Downloads", Kind::Folder, None),
                ("a.txt", Kind::File, Some(4)),
                ("b.txt", Kind::File, Some(4)),
                ("broken", Kind::Link, None),
                ("loads", Kind::Folder, None),
                ("out", Kind::Link, None),
            ]
        );
    }

    #[test]
    fn an_upload_takes_the_next_free_name() {
        let fixture = Fixture::new("upload");
        fs::write(fixture.path("Downloads/note.txt"), "first").unwrap();
        let path = fixture.resolve(Named::Downloads, "").unwrap();
        let folder = fixture.home.folder(&path).unwrap();
        let part = ".osmates-upload-1";
        let file = folder.create(part).unwrap();
        crate::files::write_all_at(&file, b"sec", 0).unwrap();
        crate::files::write_all_at(&folder.open(part).unwrap(), b"ond", 3).unwrap();
        assert!(fixture.list("Downloads").len() == 1);
        assert_eq!(folder.settle(part).unwrap().0, 6);
        assert!(!folder.publish(part, "note.txt").unwrap());
        assert!(folder.publish(part, "note 2.txt").unwrap());
        assert_eq!(
            fs::read(fixture.path("Downloads/note.txt")).unwrap(),
            b"first"
        );
        assert_eq!(
            fs::read(fixture.path("Downloads/note 2.txt")).unwrap(),
            b"second"
        );
        assert!(!fixture.path("Downloads").join(part).exists());
    }

    #[test]
    fn a_part_that_leads_elsewhere_is_not_written() {
        let fixture = Fixture::new("part");
        fs::write(fixture.path("other"), "mine").unwrap();
        fs::hard_link(fixture.path("other"), fixture.path("Downloads/part")).unwrap();
        let path = fixture.resolve(Named::Downloads, "").unwrap();
        let folder = fixture.home.folder(&path).unwrap();
        assert_eq!(fixture.refusal(folder.open("part")), Refusal::Denied);
    }

    #[test]
    fn old_parts_go_and_new_ones_stay() {
        let fixture = Fixture::new("sweep");
        let (old, new) = (
            fixture.path("Downloads/.osmates-upload-old"),
            fixture.path("Downloads/.osmates-upload-new"),
        );
        let file = File::create(&old).unwrap();
        file.set_modified(std::time::SystemTime::now() - PART_AGE * 2)
            .unwrap();
        File::create(&new).unwrap();
        let path = fixture.resolve(Named::Downloads, "").unwrap();
        fixture.home.folder(&path).unwrap().sweep(PART, PART_AGE);
        assert!(!old.exists() && new.exists());
    }

    #[test]
    fn what_the_account_may_not_do_is_refused() {
        let fixture = Fixture::new("modes");
        fs::write(fixture.path("locked"), "x").unwrap();
        fs::set_permissions(fixture.path("locked"), fs::Permissions::from_mode(0o000)).unwrap();
        let path = fixture.resolve(Named::Home, "locked").unwrap();
        // The tests may run as root, which the mode doesn't stop and the check then doesn't either.
        if fixture.home.account.uid != 0 {
            assert_eq!(fixture.refusal(fixture.home.file(&path)), Refusal::Denied);
        }
        assert_eq!(
            fixture.refusal(
                fixture
                    .home
                    .file(&fixture.path("Downloads").canonicalize().unwrap())
            ),
            Refusal::NoSuchFile
        );
    }

    #[test]
    fn a_version_changes_with_the_file() {
        let fixture = Fixture::new("version");
        fs::write(fixture.path("a"), "one").unwrap();
        let path = fixture.resolve(Named::Home, "a").unwrap();
        let before = fixture.home.file(&path).unwrap().1;
        assert_eq!(before, fixture.home.file(&path).unwrap().1);
        fs::write(fixture.path("a"), "longer").unwrap();
        assert_ne!(before.version, fixture.home.file(&path).unwrap().1.version);
    }

    #[test]
    fn the_desktops_names_are_used() {
        let text = "# comment\nXDG_DOWNLOAD_DIR=\"$HOME/T\\\"l\"\nXDG_DESKTOP_DIR=\"$HOME/\"\n\
                    XDG_DOCUMENTS_DIR=\"/data/docs\"\n";
        let root = Path::new("/home/ana");
        assert_eq!(
            user_folder(text, Named::Downloads, root),
            Some(PathBuf::from("/home/ana/T\"l"))
        );
        assert_eq!(user_folder(text, Named::Desktop, root), None);
        assert_eq!(
            user_folder(text, Named::Documents, root),
            Some(PathBuf::from("/data/docs"))
        );
        assert_eq!(user_folder("", Named::Downloads, root), None);
    }
}
