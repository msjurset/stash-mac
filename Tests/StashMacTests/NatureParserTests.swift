import XCTest
@testable import StashMac

final class NatureParserTests: XCTestCase {
    func testParseExtractsNatureJSONAndDecodesNatureData() throws {
        let raw = """
        TITLE: Golden Chanterelle (Cantharellus cibarius)
        NOTES: This is the golden chanterelle, a choice edible mushroom with blunt forked false gills. Watch out for the toxic Jack-o'-lantern (Omphalotus illudens), which has sharp true gills and grows on wood.
        TRANSCRIPT: NONE
        NATURE: {"category":"mushroom","scientific_name":"Cantharellus cibarius","common_name":"Golden Chanterelle","safety":{"status":"edible_choice","caution":"toxic_lookalikes","edibility_note":"Cook thoroughly."},"biogeography":{"regions":["US-OR","US-NY","CA-BC"],"ecoregions":["temperate_broadleaf","temperate_conifer"],"elevation_m":[0,1800],"habitat":["mixed forest"]},"seasonality":{"activity_type":"fruiting","north_months":[0,0,0,0,0,1,3,3,3,2,1,0],"regional_seasons":{"NA-NE":[0,0,0,0,0,1,3,3,3,1,0,0],"NA-PNW":[1,0,0,0,0,0,0,0,1,3,3,2]},"regional_notes":"Peaks later in PNW."},"morphology":{"traits":{"cap_shape":"funnel","hymenium":"false_gills","spore_print":"pale_yellow"},"key_features":["blunt forked ridges"],"lookalikes":[{"name":"Jack-o'-lantern (Omphalotus illudens)","toxicity":"toxic","distinguisher":"True sharp crowded gills on wood"}]}}
        """

        let parsed = AIResponseParser.parse(raw)
        XCTAssertEqual(parsed.title, "Golden Chanterelle (Cantharellus cibarius)")
        XCTAssertTrue(parsed.notes.contains("Jack-o'-lantern"))
        XCTAssertNil(parsed.transcript)
        let natureJSON = try XCTUnwrap(parsed.natureJSON)

        let data = try XCTUnwrap(natureJSON.data(using: .utf8))
        let dec = JSONDecoder()
        dec.keyDecodingStrategy = .convertFromSnakeCase
        let nature = try dec.decode(NatureData.self, from: data)
        XCTAssertEqual(nature.category, "mushroom")
        XCTAssertEqual(nature.scientificName, "Cantharellus cibarius")
        XCTAssertEqual(nature.safety?.status, "edible_choice")
        XCTAssertEqual(nature.biogeography?.regions, ["US-OR", "US-NY", "CA-BC"])
        XCTAssertEqual(nature.seasonality?.northMonths?.count, 12)
        XCTAssertEqual(nature.seasonality?.regionalSeasons?["NA-PNW"]?[10], 3)
        XCTAssertEqual(nature.morphology?.traits?["hymenium"], "false_gills")
        XCTAssertEqual(nature.morphology?.lookalikes?.count, 1)
        XCTAssertEqual(nature.morphology?.lookalikes?.first?.toxicity, "toxic")
    }

    func testParseHandlesNatureNoneAndFencedAndMalformed() {
        let noneRaw = """
        TITLE: Trail Sign
        NOTES: A wooden trail sign.
        TRANSCRIPT: Bear Mountain
        NATURE: NONE
        """
        let noneParsed = AIResponseParser.parse(noneRaw)
        XCTAssertEqual(noneParsed.transcript, "Bear Mountain")
        XCTAssertNil(noneParsed.natureJSON)

        let fencedRaw = """
        TITLE: Red Maple (Acer rubrum)
        NOTES: Common eastern deciduous tree.
        TRANSCRIPT: NONE
        NATURE:
        ```json
        {
          "category": "tree",
          "scientific_name": "Acer rubrum"
        }
        ```
        """
        let fencedParsed = AIResponseParser.parse(fencedRaw)
        XCTAssertNotNil(fencedParsed.natureJSON)
        XCTAssertTrue(fencedParsed.natureJSON?.contains("Acer rubrum") == true)

        let brokenRaw = """
        TITLE: Unknown Mushroom
        NOTES: Small brown cap.
        TRANSCRIPT: NONE
        NATURE: {not valid json
        """
        let brokenParsed = AIResponseParser.parse(brokenRaw)
        XCTAssertEqual(brokenParsed.title, "Unknown Mushroom")
        XCTAssertNil(brokenParsed.natureJSON)
    }

    func testAtlasHTMLBuilderEmbedsSpecimenAndEscapesScriptTags() throws {
        let nature = NatureData(
            category: "mushroom",
            scientificName: "Cantharellus formosus",
            commonName: "Pacific Golden Chanterelle",
            safety: NatureSafety(status: "edible_choice", caution: "toxic_lookalikes", edibilityNote: "Cook thoroughly"),
            biogeography: NatureBiogeography(regions: ["US-OR", "US-WA", "CA-BC"], ecoregions: ["temperate_conifer"]),
            seasonality: NatureSeasonality(
                activityType: "fruiting",
                northMonths: [1, 0, 0, 0, 0, 0, 0, 0, 2, 3, 3, 2],
                regionalSeasons: ["NA-PNW": [1, 0, 0, 0, 0, 0, 0, 0, 2, 3, 3, 2]],
                regionalNotes: "Autumn peak under Douglas-fir."
            ),
            morphology: NatureMorphology(
                traits: ["hymenium": "false_gills"],
                keyFeatures: ["Blunt forked ridges"],
                lookalikes: [
                    NatureLookalike(name: "Jack-o'-lantern </script>", toxicity: "toxic", distinguisher: "Sharp true gills")
                ]
            )
        )

        let itemJSON = """
        {
          "id": "item-chanterelle-1",
          "type": "image",
          "title": "Pacific Golden Chanterelle",
          "tags": [],
          "created_at": "2026-10-15T12:00:00Z",
          "updated_at": "2026-10-15T12:00:00Z"
        }
        """
        let dec = JSONDecoder()
        dec.keyDecodingStrategy = .convertFromSnakeCase
        dec.dateDecodingStrategy = .iso8601
        var item = try dec.decode(StashItem.self, from: Data(itemJSON.utf8))
        item.metadata = ItemMetadata(nature: nature)

        let html = NatureAtlasHTMLBuilder.buildHTML(focusedItem: item, allItems: [item], initialTab: .safety)
        XCTAssertTrue(html.contains("Pacific Golden Chanterelle"))
        XCTAssertTrue(html.contains("Cantharellus formosus"))
        XCTAssertTrue(html.contains("NA-PNW"))
        XCTAssertTrue(html.contains("\"safety\""))
        XCTAssertFalse(html.contains("Jack-o'-lantern </script>"))
        XCTAssertTrue(html.contains("<\\/script>"))
    }
}
