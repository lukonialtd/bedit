use rustix::fd::OwnedFd;
use rustix::fs::{self, Mode, OFlags, RenameFlags, ResolveFlags};
use std::io::{self, Write};
use std::os::fd::{AsFd, FromRawFd, IntoRawFd};

pub struct TrustedDir {
    fd: OwnedFd,
}

fn component(name: &str) -> io::Result<&str> {
    if name.is_empty() || matches!(name, "." | "..") || name.contains('/') {
        Err(io::Error::new(
            io::ErrorKind::InvalidInput,
            "invalid path component",
        ))
    } else {
        Ok(name)
    }
}

impl TrustedDir {
    pub fn open_absolute(path: &std::path::Path) -> io::Result<Self> {
        let relative = path.strip_prefix("/").map_err(|_| {
            io::Error::new(io::ErrorKind::InvalidInput, "trusted root must be absolute")
        })?;
        let root = fs::open(
            "/",
            OFlags::RDONLY | OFlags::DIRECTORY | OFlags::CLOEXEC | OFlags::NOFOLLOW,
            Mode::empty(),
        )?;
        let fd = fs::openat2(
            &root,
            relative,
            OFlags::RDONLY | OFlags::DIRECTORY | OFlags::CLOEXEC | OFlags::NOFOLLOW,
            Mode::empty(),
            ResolveFlags::BENEATH | ResolveFlags::NO_SYMLINKS | ResolveFlags::NO_MAGICLINKS,
        )?;
        Ok(Self { fd })
    }

    pub fn child_dir(&self, name: &str) -> io::Result<Self> {
        let name = component(name)?;
        let fd = fs::openat2(
            &self.fd,
            name,
            OFlags::RDONLY | OFlags::DIRECTORY | OFlags::CLOEXEC | OFlags::NOFOLLOW,
            Mode::empty(),
            ResolveFlags::BENEATH | ResolveFlags::NO_SYMLINKS | ResolveFlags::NO_MAGICLINKS,
        )?;
        Ok(Self { fd })
    }

    pub fn child_dir_create(&self, name: &str, mode: u32) -> io::Result<Self> {
        let name = component(name)?;
        match fs::mkdirat(&self.fd, name, Mode::from_raw_mode(mode)) {
            Ok(()) => {}
            Err(rustix::io::Errno::EXIST) => {}
            Err(error) => return Err(error.into()),
        }
        self.child_dir(name)
    }

    pub fn create_file(&self, name: &str, mode: u32) -> io::Result<std::fs::File> {
        let fd = fs::openat2(
            &self.fd,
            component(name)?,
            OFlags::WRONLY | OFlags::CREATE | OFlags::EXCL | OFlags::NOFOLLOW | OFlags::CLOEXEC,
            Mode::from_raw_mode(mode),
            ResolveFlags::BENEATH | ResolveFlags::NO_SYMLINKS | ResolveFlags::NO_MAGICLINKS,
        )?;
        let stat = fs::fstat(&fd)?;
        if fs::FileType::from_raw_mode(stat.st_mode) != fs::FileType::RegularFile
            || stat.st_nlink != 1
        {
            return Err(io::Error::new(
                io::ErrorKind::InvalidData,
                "created inode is not a single-link regular file",
            ));
        }
        // SAFETY: ownership is transferred exactly once from OwnedFd to File.
        Ok(unsafe { std::fs::File::from_raw_fd(fd.into_raw_fd()) })
    }

    pub fn write_noreplace(
        &self,
        final_name: &str,
        staging_name: &str,
        bytes: &[u8],
        mode: u32,
    ) -> io::Result<()> {
        let final_name = component(final_name)?;
        let staging_name = component(staging_name)?;
        let mut file = self.create_file(staging_name, mode)?;
        let result = (|| {
            file.write_all(bytes)?;
            file.sync_all()?;
            fs::renameat_with(
                &self.fd,
                staging_name,
                &self.fd,
                final_name,
                RenameFlags::NOREPLACE,
            )?;
            fs::fsync(&self.fd)?;
            Ok(())
        })();
        if result.is_err() {
            let _ = fs::unlinkat(&self.fd, staging_name, fs::AtFlags::empty());
        }
        result
    }

    pub fn as_fd(&self) -> impl AsFd + '_ {
        self.fd.as_fd()
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::fs;
    use std::os::unix::fs::symlink;

    fn base(name: &str) -> std::path::PathBuf {
        std::env::temp_dir().join(format!("bedit-trusted-fd-{name}-{}", std::process::id()))
    }

    #[test]
    fn rejects_symlinked_component_and_final_destination() {
        let base = base("links");
        let _ = fs::remove_dir_all(&base);
        fs::create_dir_all(base.join("repo")).unwrap();
        fs::create_dir_all(base.join("victim")).unwrap();
        fs::write(base.join("victim/sentinel"), b"unchanged").unwrap();
        let root = TrustedDir::open_absolute(&base).unwrap();
        symlink(base.join("victim"), base.join("repo/child")).unwrap();
        let repo = root.child_dir("repo").unwrap();
        assert!(repo.child_dir("child").is_err());
        symlink(base.join("victim/sentinel"), base.join("repo/final")).unwrap();
        assert!(repo
            .write_noreplace("final", ".stage", b"attack", 0o600)
            .is_err());
        assert_eq!(
            fs::read(base.join("victim/sentinel")).unwrap(),
            b"unchanged"
        );
        fs::remove_dir_all(base).unwrap();
    }

    #[test]
    fn opened_directory_survives_pathname_swap_without_redirecting() {
        let base = base("swap");
        let _ = fs::remove_dir_all(&base);
        fs::create_dir_all(base.join("repo/records")).unwrap();
        fs::create_dir_all(base.join("victim")).unwrap();
        let root = TrustedDir::open_absolute(&base).unwrap();
        let repo = root.child_dir("repo").unwrap();
        let records = repo.child_dir("records").unwrap();
        fs::rename(base.join("repo/records"), base.join("detached")).unwrap();
        symlink(base.join("victim"), base.join("repo/records")).unwrap();
        records
            .write_noreplace("record", ".stage", b"safe", 0o600)
            .unwrap();
        assert_eq!(fs::read(base.join("detached/record")).unwrap(), b"safe");
        assert!(fs::read_dir(base.join("victim")).unwrap().next().is_none());
        fs::remove_file(base.join("repo/records")).unwrap();
        fs::remove_dir_all(base).unwrap();
    }
}
