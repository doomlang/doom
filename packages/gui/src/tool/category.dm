// Kinds of programs, which each system names differently.
import { Step } from "./project.dm";

export struct Category {
    macos: str;
    linux: str;
    // The section of a package for Debian.
    section: str;
}

export function categoryOf(name: str): Step<Category> {
    const (macos, linux, section) = match (name.toLowerAscii().asStr()) {
        "utility" => ("utilities", "Utility", "utils"),
        "development" => ("developer-tools", "Development", "devel"),
        "graphics" => ("graphics-design", "Graphics", "graphics"),
        "photo" => ("photography", "Graphics;Photography", "graphics"),
        "music" => ("music", "AudioVideo;Audio", "sound"),
        "video" => ("video", "AudioVideo;Video", "video"),
        "game" => ("games", "Game", "games"),
        "education" => ("education", "Education", "education"),
        "finance" => ("finance", "Office;Finance", "misc"),
        "office" => ("productivity", "Office", "editors"),
        "network" => ("social-networking", "Network", "net"),
        "news" => ("news", "Network;News", "news"),
        "science" => ("education", "Science", "science"),
        "health" => ("healthcare-fitness", "Utility", "misc"),
        _ => {
            return Err(`there is no category '${name}', only Utility, Development, Graphics, Photo, Music, Video, Game, Education, Finance, Office, Network, News, Science, and Health`);
        },
    };
    return Ok(Category { macos: macos, linux: linux, section: section });
}
