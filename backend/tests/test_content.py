import unittest
from uuid import uuid4
from app.content import Actor, Derivative, Page, Revision, quarantine


class PublicationTests(unittest.TestCase):
    def setUp(self):
        self.owner = Actor(uuid4(), "owner", True)
        self.customer = Actor(uuid4(), "customer")
        self.private = {}
        self.data = b"\x89PNG\r\n\x1a\nsynthetic"
        self.upload = quarantine(self.owner, "branding", "image/png", self.data,
                                 self.private.__setitem__)

    def test_access(self):
        for actor in (self.customer, Actor(uuid4(), "owner"), Actor(uuid4(), "staff", True)):
            with self.assertRaises(PermissionError):
                quarantine(actor, "branding", "image/png", self.data, self.private.__setitem__)
            with self.assertRaises(PermissionError):
                Page().draft(actor, Revision("Test", "en"))

    def test_quarantine(self):
        for mime, data in (("image/png", b"<svg>"), ("image/svg+xml", self.data),
                           ("image/jpeg", self.data), ("image/png", self.data + bytes(5242880))):
            with self.assertRaises(ValueError):
                quarantine(self.owner, "branding", mime, data, self.private.__setitem__)
        self.assertEqual(len(self.private), 1)
        attachment = quarantine(self.customer, "attachment", "image/png", self.data,
                                self.private.__setitem__)
        with self.assertRaises(ValueError):
            Page().draft(self.owner, Revision("Test", "en", attachment, "Private"))

    def test_derivative(self):
        source = self.upload.private_id
        page = Page().draft(self.owner, Revision("Test", "en", self.upload, "Truck"))
        for unsafe in (None, Derivative(source, source, 1, 1), Derivative(uuid4(), uuid4(), 1, 1),
                       Derivative(source, uuid4(), 5000, 5000)):
            with self.assertRaises(ValueError):
                page.publish(self.owner, 1, lambda *_: unsafe)
        handle = uuid4()
        live = page.publish(self.owner, 1, lambda *_: Derivative(source, handle, 12, 12))
        self.assertEqual(live.derivative, handle)
        self.assertIsNone(live.withdraw(self.owner).derivative)

    def test_knowledge(self):
        owner = self.owner
        page = Page().draft(owner, Revision("One", "en")).publish(owner, 1, None)
        self.assertIsNone(page.knowledge("en"))
        with self.assertRaises(PermissionError):
            page.approve_knowledge(self.customer, 1)
        page = page.approve_knowledge(owner, 1).draft(owner, Revision("Two", "en"))
        self.assertEqual(page.knowledge("en"), (1, "One"))
        self.assertIsNone(page.knowledge("kn"))
        page = page.publish(owner, 2, None)
        self.assertIsNone(page.knowledge("en"))
        restored = page.restore(owner, 1)
        self.assertEqual(restored.live, 2)
        self.assertEqual(restored.events[-1].revision, 3)
        self.assertEqual(restored.versions[2], restored.versions[0])
        page = restored.publish(owner, 3, None).approve_knowledge(owner, 3)
        self.assertIsNone(page.withdraw(owner).knowledge("en"))
