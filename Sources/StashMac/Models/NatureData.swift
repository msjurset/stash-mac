import Foundation

/// Structured biogeographic, seasonality, safety, and morphological profile
/// stored inside `item.metadata["nature"]` for natural specimens (mushrooms,
/// trees, birds, plants, insects, wildlife).
///
/// NOTE: `StashCLI` decodes `StashItem` with `keyDecodingStrategy = .convertFromSnakeCase`,
/// so `CodingKeys` MUST use camelCase identifiers (never explicit `"snake_case"` raw values).
struct NatureData: Codable, Equatable, Hashable {
    var category: String?
    var scientificName: String?
    var commonName: String?
    var safety: NatureSafety?
    var biogeography: NatureBiogeography?
    var seasonality: NatureSeasonality?
    var morphology: NatureMorphology?

    enum CodingKeys: String, CodingKey {
        case category
        case scientificName
        case commonName
        case safety
        case biogeography
        case seasonality
        case morphology
    }

    init(
        category: String? = nil,
        scientificName: String? = nil,
        commonName: String? = nil,
        safety: NatureSafety? = nil,
        biogeography: NatureBiogeography? = nil,
        seasonality: NatureSeasonality? = nil,
        morphology: NatureMorphology? = nil
    ) {
        self.category = category
        self.scientificName = scientificName
        self.commonName = commonName
        self.safety = safety
        self.biogeography = biogeography
        self.seasonality = seasonality
        self.morphology = morphology
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        category = try? c.decodeIfPresent(String.self, forKey: .category)
        scientificName = try? c.decodeIfPresent(String.self, forKey: .scientificName)
        commonName = try? c.decodeIfPresent(String.self, forKey: .commonName)
        safety = try? c.decodeIfPresent(NatureSafety.self, forKey: .safety)
        biogeography = try? c.decodeIfPresent(NatureBiogeography.self, forKey: .biogeography)
        seasonality = try? c.decodeIfPresent(NatureSeasonality.self, forKey: .seasonality)
        morphology = try? c.decodeIfPresent(NatureMorphology.self, forKey: .morphology)
    }

    var hasContent: Bool {
        if let cat = category?.trimmingCharacters(in: .whitespacesAndNewlines), !cat.isEmpty { return true }
        if let sci = scientificName?.trimmingCharacters(in: .whitespacesAndNewlines), !sci.isEmpty { return true }
        if let com = commonName?.trimmingCharacters(in: .whitespacesAndNewlines), !com.isEmpty { return true }
        if let regs = biogeography?.regions, !regs.isEmpty { return true }
        if let looks = morphology?.lookalikes, !looks.isEmpty { return true }
        return false
    }
}

struct NatureSafety: Codable, Equatable, Hashable {
    var status: String?
    var caution: String?
    var edibilityNote: String?

    enum CodingKeys: String, CodingKey {
        case status
        case caution
        case edibilityNote
    }

    init(status: String? = nil, caution: String? = nil, edibilityNote: String? = nil) {
        self.status = status
        self.caution = caution
        self.edibilityNote = edibilityNote
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        status = try? c.decodeIfPresent(String.self, forKey: .status)
        caution = try? c.decodeIfPresent(String.self, forKey: .caution)
        edibilityNote = try? c.decodeIfPresent(String.self, forKey: .edibilityNote)
    }
}

struct NatureBiogeography: Codable, Equatable, Hashable {
    var regions: [String]?
    var ecoregions: [String]?
    var elevationM: [Int]?
    var habitat: [String]?

    enum CodingKeys: String, CodingKey {
        case regions
        case ecoregions
        case elevationM
        case habitat
    }

    init(regions: [String]? = nil, ecoregions: [String]? = nil, elevationM: [Int]? = nil, habitat: [String]? = nil) {
        self.regions = regions
        self.ecoregions = ecoregions
        self.elevationM = elevationM
        self.habitat = habitat
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        regions = try? c.decodeIfPresent([String].self, forKey: .regions)
        ecoregions = try? c.decodeIfPresent([String].self, forKey: .ecoregions)
        elevationM = try? c.decodeIfPresent([Int].self, forKey: .elevationM)
        habitat = try? c.decodeIfPresent([String].self, forKey: .habitat)
    }
}

struct NatureSeasonality: Codable, Equatable, Hashable {
    var activityType: String?
    var northMonths: [Int]?
    var southMonths: [Int]?
    var regionalSeasons: [String: [Int]]?
    var regionalNotes: String?

    enum CodingKeys: String, CodingKey {
        case activityType
        case northMonths
        case southMonths
        case regionalSeasons
        case regionalNotes
    }

    init(
        activityType: String? = nil,
        northMonths: [Int]? = nil,
        southMonths: [Int]? = nil,
        regionalSeasons: [String: [Int]]? = nil,
        regionalNotes: String? = nil
    ) {
        self.activityType = activityType
        self.northMonths = northMonths
        self.southMonths = southMonths
        self.regionalSeasons = regionalSeasons
        self.regionalNotes = regionalNotes
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        activityType = try? c.decodeIfPresent(String.self, forKey: .activityType)
        northMonths = try? c.decodeIfPresent([Int].self, forKey: .northMonths)
        southMonths = try? c.decodeIfPresent([Int].self, forKey: .southMonths)
        regionalSeasons = try? c.decodeIfPresent([String: [Int]].self, forKey: .regionalSeasons)
        regionalNotes = try? c.decodeIfPresent(String.self, forKey: .regionalNotes)
    }
}

struct NatureMorphology: Codable, Equatable, Hashable {
    var traits: [String: String]?
    var keyFeatures: [String]?
    var lookalikes: [NatureLookalike]?

    enum CodingKeys: String, CodingKey {
        case traits
        case keyFeatures
        case lookalikes
    }

    init(traits: [String: String]? = nil, keyFeatures: [String]? = nil, lookalikes: [NatureLookalike]? = nil) {
        self.traits = traits
        self.keyFeatures = keyFeatures
        self.lookalikes = lookalikes
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        traits = try? c.decodeIfPresent([String: String].self, forKey: .traits)
        keyFeatures = try? c.decodeIfPresent([String].self, forKey: .keyFeatures)
        lookalikes = try? c.decodeIfPresent([NatureLookalike].self, forKey: .lookalikes)
    }
}

struct NatureLookalike: Codable, Equatable, Hashable {
    var name: String
    var toxicity: String?
    var distinguisher: String?

    enum CodingKeys: String, CodingKey {
        case name
        case toxicity
        case distinguisher
    }

    init(name: String, toxicity: String? = nil, distinguisher: String? = nil) {
        self.name = name
        self.toxicity = toxicity
        self.distinguisher = distinguisher
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        name = (try? c.decodeIfPresent(String.self, forKey: .name)) ?? ""
        toxicity = try? c.decodeIfPresent(String.self, forKey: .toxicity)
        distinguisher = try? c.decodeIfPresent(String.self, forKey: .distinguisher)
    }
}
