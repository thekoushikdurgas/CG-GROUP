"""Pure policy for branding and published knowledge.

Adapters must supply verified identity and scanner results from trusted storage.
Save each returned page and its audit event together under an optimistic lock.
Only the derivative handle may be resolved by a public delivery adapter.
"""
from dataclasses import dataclass, replace
from typing import Callable
from uuid import UUID, uuid4


@dataclass(frozen=True)
class Actor:
    user: UUID
    role: str
    mfa: bool = False

    def require_owner(self):
        if self.role != "owner" or self.mfa is not True:
            raise PermissionError("Owner MFA required")


@dataclass(frozen=True)
class Derivative:
    source: UUID
    handle: UUID
    width: int
    height: int


@dataclass(frozen=True)
class Upload:
    private_id: UUID
    purpose: str
    uploader: UUID
    mime: str


def quarantine(actor: Actor, purpose: str, mime: str, data: bytes,
               write_private: Callable[[UUID, bytes], None]) -> Upload:
    if purpose == "branding":
        actor.require_owner()
    elif purpose != "attachment" or actor.role != "customer":
        raise PermissionError("Upload purpose denied")
    signatures = {"image/png": b"\x89PNG\r\n\x1a\n", "image/jpeg": b"\xff\xd8\xff"}
    if mime not in signatures or not data.startswith(signatures[mime]):
        raise ValueError("Image signature mismatch")
    if not len(signatures[mime]) < len(data) <= 5 * 1024 * 1024:
        raise ValueError("Invalid upload size")
    upload = Upload(uuid4(), purpose, actor.user, mime)
    write_private(upload.private_id, data)
    return upload


def display_image(upload: Upload, scan_and_render: Callable[[Upload, int], Derivative | None]):
    """The adapter must scan and re-encode without metadata under the pixel budget."""
    if upload.purpose != "branding":
        raise PermissionError("Private attachment")
    limit = 16_000_000
    image = scan_and_render(upload, limit)
    if (not image or image.source != upload.private_id or image.handle == image.source
            or min(image.width, image.height) < 1 or image.width * image.height > limit):
        raise ValueError("No safe derivative")
    return image.handle


@dataclass(frozen=True)
class Revision:
    text: str
    locale: str
    image: Upload | None = None
    alt: str = ""


@dataclass(frozen=True)
class Event:
    actor: UUID
    action: str
    revision: int


@dataclass(frozen=True)
class Page:
    versions: tuple[Revision, ...] = ()
    live: int | None = None
    derivative: UUID | None = None
    approved: bool = False
    events: tuple[Event, ...] = ()

    def change(self, actor: Actor, action: str, revision: int, **fields):
        actor.require_owner()
        event = Event(actor.user, action, revision)
        return replace(self, events=self.events + (event,), **fields)

    def draft(self, actor: Actor, revision: Revision):
        actor.require_owner()
        if not revision.text.strip() or not revision.locale.strip() or "<" in revision.text:
            raise ValueError("Use localized plain text")
        if revision.image and (not revision.alt.strip() or revision.image.purpose != "branding"):
            raise ValueError("Brand image and alternative text required")
        return self.change(actor, "draft", len(self.versions) + 1,
                           versions=self.versions + (revision,))

    def restore(self, actor: Actor, number: int):
        actor.require_owner()
        if not 1 <= number <= len(self.versions):
            raise ValueError("Unknown revision")
        return self.change(actor, "restore", len(self.versions) + 1,
                           versions=self.versions + (self.versions[number - 1],))

    def publish(self, actor: Actor, number: int, scan_and_render):
        actor.require_owner()
        if not number or number != len(self.versions) or self.live == number:
            raise ValueError("Publish the latest draft only")
        upload = self.versions[-1].image
        handle = display_image(upload, scan_and_render) if upload else None
        return self.change(actor, "publish", number, live=number, derivative=handle, approved=False)

    def withdraw(self, actor: Actor):
        if not self.live:
            raise ValueError("No publication")
        return self.change(actor, "withdraw", self.live, live=None, derivative=None, approved=False)

    def approve_knowledge(self, actor: Actor, number: int):
        if not self.live or number != self.live:
            raise ValueError("Review the current publication")
        return self.change(actor, "approve_knowledge", number, approved=True)

    def knowledge(self, locale: str) -> tuple[int, str] | None:
        """Return cited public text only. No commands, user records or raw media."""
        if self.live and self.approved:
            item = self.versions[self.live - 1]
            if item.locale == locale:
                return self.live, item.text
        return None
