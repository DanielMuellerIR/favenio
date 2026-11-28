# Third-party software

The Favenio macOS apps include
[Sparkle 2.9.4](https://github.com/sparkle-project/Sparkle), an open-source
software update framework distributed under the MIT license and additional
compatible notices for bundled components.

Every built app contains Sparkle's complete upstream license text as
`Contents/Resources/Sparkle-LICENSE.txt`.

The macOS and Linux apps include [memchr](https://crates.io/crates/memchr) in
their optional content matcher. They ship its upstream MIT license in
`Memchr-LICENSE.txt`.

The macOS and Linux apps link the Rust application core. The license texts
and versions of its linked dependencies are in the macOS app's
`Contents/Resources/Rust-Licenses` and the Linux package's `licenses/rust`.
