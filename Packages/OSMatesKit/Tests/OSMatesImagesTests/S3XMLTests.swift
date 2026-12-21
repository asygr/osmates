import Foundation
import Testing

@testable import OSMatesImages

// S3's XML bodies, from the samples of S3's "Error responses" and the ListObjectsV2 reference (ADR-0260 point 3).
@Suite(.timeLimit(.minutes(1))) struct S3XMLTests {
    @Test func readsAnErrorsCodeAndMessage() {
        let body = """
            <?xml version="1.0" encoding="UTF-8"?>
            <Error>
              <Code>NoSuchKey</Code>
              <Message>The resource you requested does not exist</Message>
              <Resource>/mybucket/myfoto.jpg</Resource>
              <RequestId>4442587FB7D0A2F9</RequestId>
            </Error>
            """
        #expect(
            S3XML.error(in: Data(body.utf8))
                == S3XML.ErrorBody(code: "NoSuchKey", message: "The resource you requested does not exist"))
    }

    @Test func aBodyThatIsNoErrorHasNoCode() {
        #expect(S3XML.error(in: Data()) == nil)
        #expect(S3XML.error(in: Data("<html><body>Bad Gateway</body></html>".utf8)) == nil)
        #expect(S3XML.error(in: Data("{\"errors\":[]}".utf8)) == nil)
    }

    @Test func readsAListPage() throws {
        let body = """
            <?xml version="1.0" encoding="UTF-8"?>
            <ListBucketResult xmlns="http://s3.amazonaws.com/doc/2006-03-01/">
                <Name>bucket</Name>
                <Prefix/>
                <KeyCount>2</KeyCount>
                <MaxKeys>2</MaxKeys>
                <IsTruncated>true</IsTruncated>
                <Contents>
                    <Key>my-image.jpg</Key>
                    <LastModified>2009-10-12T17:50:30.000Z</LastModified>
                    <ETag>"fba9dede5f27731c9771645a39863328"</ETag>
                    <Size>434234</Size>
                    <StorageClass>STANDARD</StorageClass>
                    <Owner><ID>75aa57f09aa0c8caeab4f8c24e99d10f8e7faeebf76c078efc7c6caea54ba06a</ID></Owner>
                </Contents>
                <Contents>
                    <Key>a &amp; b</Key>
                    <LastModified>2009-10-12T17:50:31Z</LastModified>
                    <ETag>&quot;9b2cf535f27731c974343645a3985328&quot;</ETag>
                    <Size>0</Size>
                </Contents>
                <NextContinuationToken>1ueGcxLPRx1Tr/XYExHnhbYLgveDs2J/wm36Hy4vbOwM=</NextContinuationToken>
            </ListBucketResult>
            """
        let page = try S3XML.listPage(Data(body.utf8), prefix: "")
        #expect(
            page.objects == [
                S3ListedObject(
                    key: "my-image.jpg", etag: "\"fba9dede5f27731c9771645a39863328\"", size: 434_234,
                    lastModified: Date(timeIntervalSince1970: 1_255_369_830)),
                S3ListedObject(
                    key: "a & b", etag: "\"9b2cf535f27731c974343645a3985328\"", size: 0,
                    lastModified: Date(timeIntervalSince1970: 1_255_369_831)),
            ])
        #expect(page.next == "1ueGcxLPRx1Tr/XYExHnhbYLgveDs2J/wm36Hy4vbOwM=")
    }

    @Test func theLastPageHasNoNext() throws {
        let body = "<ListBucketResult><IsTruncated>false</IsTruncated><KeyCount>0</KeyCount></ListBucketResult>"
        #expect(try S3XML.listPage(Data(body.utf8), prefix: "machines/") == S3ListPage(objects: [], next: nil))
    }

    // With a delimiter, each common prefix once, under the prefix asked (ListObjectsV2's `CommonPrefixes`).
    @Test func aPageListsItsCommonPrefixes() throws {
        let body = """
            <ListBucketResult><IsTruncated>false</IsTruncated><Delimiter>/</Delimiter>\
            <CommonPrefixes><Prefix>machines/4f1c/</Prefix></CommonPrefixes>\
            <CommonPrefixes><Prefix>machines/9b2e/</Prefix></CommonPrefixes></ListBucketResult>
            """
        let page = try S3XML.listPage(Data(body.utf8), prefix: "machines/")
        #expect(page.prefixes == ["machines/4f1c/", "machines/9b2e/"] && page.objects.isEmpty)
        for stray in ["other/4f1c/", "machines/"] {
            let outside = """
                <ListBucketResult><IsTruncated>false</IsTruncated>\
                <CommonPrefixes><Prefix>\(stray)</Prefix></CommonPrefixes></ListBucketResult>
                """
            #expect(throws: S3Error.self, "\(stray)") { try S3XML.listPage(Data(outside.utf8), prefix: "machines/") }
        }
    }

    // `encoding-type=url` (ListObjectsV2's `EncodingType`); bytes that are no UTF-8 fail only their own name.
    @Test func decodesTheKeysOfAnEncodedPage() throws {
        let contents = ["machines/a+%2B%01", "machines/%CC%81", "machines/%FF", "machines/100%"].map { key in
            """
            <Contents><Key>\(key)</Key><LastModified>2009-10-12T17:50:30.000Z</LastModified><ETag>"x"</ETag>\
            <Size>1</Size></Contents>
            """
        }.joined()
        let body = """
            <ListBucketResult><IsTruncated>false</IsTruncated><EncodingType>url</EncodingType>\(contents)\
            <CommonPrefixes><Prefix>machines%2F4f1c%2F</Prefix></CommonPrefixes></ListBucketResult>
            """
        let page = try S3XML.listPage(Data(body.utf8), prefix: "machines/")
        #expect(
            page.objects.map { Array($0.key.utf8) }
                == [
                    "machines/a +\u{1}", "machines/\u{301}", "machines/\u{FFFD}", "machines/100%",
                ].map { Array($0.utf8) })
        #expect(page.prefixes == ["machines/4f1c/"])
    }

    // A garbage collector deletes what a listing names, so a page that strays out of its prefix is refused.
    @Test func refusesAPageItCantTrust() {
        let outside = """
            <ListBucketResult><IsTruncated>false</IsTruncated><Contents><Key>other/a</Key>\
            <LastModified>2009-10-12T17:50:30.000Z</LastModified><ETag>"x"</ETag><Size>1</Size></Contents>\
            </ListBucketResult>
            """
        let cut = "<ListBucketResult><IsTruncated>true</IsTruncated></ListBucketResult>"
        let undescribed = """
            <ListBucketResult><IsTruncated>false</IsTruncated><Contents><Key>machines/a</Key></Contents>\
            </ListBucketResult>
            """
        for body in [outside, cut, undescribed, "<Error><Code>AccessDenied</Code></Error>", "not XML"] {
            #expect(throws: S3Error.self) { try S3XML.listPage(Data(body.utf8), prefix: "machines/") }
        }
    }
}
