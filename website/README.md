# Website content

The text of the website, one Markdown file for each page. The front matter
has the title, a description for search engines and previews, the path, and
the place in the navigation. Pages without `order` are not in it.

| File | Page |
|---|---|
| [index.md](index.md) | start page |
| [features.md](features.md) | what the language offers, with examples |
| [getting-started.md](getting-started.md) | installation and the first program |
| [tour.md](tour.md) | the language in ten minutes |
| [performance.md](performance.md) | benchmarks and how they were made |
| [ai-agents.md](ai-agents.md) | working with AI agents |
| [safety.md](safety.md) | what is checked, and what is not |
| [library.md](library.md) | overview of the standard library |
| [registry.md](registry.md) | packages and the registry |
| [comparison.md](comparison.md) | DOOM next to C, C++, Rust, Zig, Go, and TypeScript |
| [faq.md](faq.md) | questions and answers |
| [roadmap.md](roadmap.md) | what is done and what comes next |
| [facts.md](facts.md) | short texts and numbers for posts and press |

## Rules for changes

- The documentation in [docs](../docs) stays the reference. Link to it
  instead of repeating it.
- Every number has a source: `performance.md` says how it was measured.
  Measure again before changing one, and never compare numbers from
  different machines.
- Say what is missing. [STATUS.md](../STATUS.md) has the current limits.
- Blocks marked `typescript` are complete programs. `doom test tests/tools`
  checks that they build.
- Do not use pictures, fonts, or logos of the video game DOOM. The language is
  not related to it, and the FAQ says so.
