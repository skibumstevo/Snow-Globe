// Reading a small file that something else wrote: Claude's session status
// files and the screen saver's look file. Whatever stands at such a path is
// read only if it is an ordinary file no larger than its reader expects, and
// never in a way that could wait or fill memory. Compiled into the app, the
// screen saver and the tests.

import Foundation

enum SmallFile {
    /// The contents of the regular file at `url`, if it holds at most
    /// `limit` bytes; otherwise nil, as for a file that is missing.
    ///
    /// A link at the last component is not followed, and the size is asked
    /// of the file that was opened, never of its path, so no link and no
    /// change made between the two can bring in a larger file. A named pipe
    /// or a device is opened without waiting and then refused, as anything
    /// that is not a regular file is. At most one byte more than `limit` is
    /// read, to notice a file that grew after its size was asked.
    static func contents(of url: URL, atMost limit: Int) -> Data? {
        let descriptor = open(url.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard descriptor >= 0 else { return nil }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        var info = stat()
        guard fstat(descriptor, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
              info.st_size <= limit else { return nil }
        guard let data = try? handle.read(upToCount: limit + 1), data.count <= limit else { return nil }
        return data
    }
}
