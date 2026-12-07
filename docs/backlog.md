# Backlog

Things that came up while using rawrr and are not built yet. Before building one, check the
non-goals in `README.md`; a bigger one gets a decision record. Each row is tracked as a GitHub issue.

| What | Issue | Until then |
|---|---|---|
| Start a project from an existing repo (`rawrr new --import <path or url>`). | [#5](https://github.com/UwUTastisch/rawrrness/issues/5) | Create the project with any session, then push your repo into it: `git push <repo>/data/projects/<p>/repo.git HEAD:main`. |
| Change a session's attributes after creation. | [#3](https://github.com/UwUTastisch/rawrrness/issues/3) | `rawrr rm <id>` and `rawrr new` again. The session folder stays in `data/removed/`. |
| Re-run `test/host/config-check.sh` with the opencode version in the images (2.4.2; the check passed with 2.2.6). | [#4](https://github.com/UwUTastisch/rawrrness/issues/4) | `test/host/config-check.sh --image localhost/rawrr/fedora:latest` |
