# jujutsu.nvim

A Neovim plugin for Jujutsu: browse the change log and run jj operations on the changes in it.

## Language

### Diffing

**Branch diff**:
Everything a branch adds since its fork point with a base, shown as one diff, like a pull request.
_Avoid_: PR diff, range diff, compare

**Branch**:
The bookmark or change whose work a branch diff shows.
_Avoid_: source (that is a rebase or squash term), head, target

**Base**:
The bookmark, change or `trunk()` a branch is measured against in a branch diff.
_Avoid_: parent, destination, target

**Fork point**:
The commit where a branch and its base last shared history; a branch diff starts from it, not from the base itself.
_Avoid_: merge base, common ancestor

**Parent bookmark**:
A bookmark a branch stacks on: the first one met on a path from the branch down to trunk.
_Avoid_: base bookmark, upstream, ancestor bookmark

**Bookmark group**:
The bookmarks, local and remote, that point at the same commit, offered as a single choice.
_Avoid_: bookmark set, synced bookmark
