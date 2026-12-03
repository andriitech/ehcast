import Foundation

extension DictationModel {
    struct PinnedFile: Sendable, Equatable {
        let repository: String
        let revision: String
        let path: String
        let size: Int64
        let sha256: String
    }

    private typealias Entry = (path: String, size: Int64, sha256: String)

    /// Embedded so a download never trusts the Hub's own listing for sizes or hashes.
    var pinnedFiles: [PinnedFile] {
        let own = Self.pinned(repository: repository, revision: revision, files: ownFiles)
        guard isQwen else { return own }
        return own + Self.pinned(
            repository: "Qwen/Qwen3-ASR-0.6B", revision: "5eb144179a02acc5e5ba31e748d22b0cf3e303b0",
            files: Self.qwenTokenizerFiles)
    }

    private var ownFiles: [Entry] {
        switch self {
        case .ultra: Self.ultraFiles
        case .redux: Self.reduxFiles
        case .qwenSmall: Self.qwenSmallFiles
        case .qwenLarge: Self.qwenLargeFiles
        }
    }

    private static func pinned(repository: String, revision: String, files: [Entry]) -> [PinnedFile] {
        files.map {
            PinnedFile(repository: repository, revision: revision, path: $0.path, size: $0.size, sha256: $0.sha256)
        }
    }

    private static let ultraFiles: [Entry] = [
        ("Decoder.mlmodelc/analytics/coremldata.bin", 243,
         "fe92b6cfaa012abd5248c0bc877832f19807015abffc60d87b8ccc8ccb48b3b5"),
        ("Decoder.mlmodelc/coremldata.bin", 560,
         "3b06e66768f0df7e21795f50e2b29300e33eeb1a2579dc42c695279c2d308497"),
        ("Decoder.mlmodelc/model.mil", 13110,
         "956f600207f88396017ca5c96cfa3acd5bfee60835a5b44b762e033a8fb28955"),
        ("Decoder.mlmodelc/weights/weight.bin", 23604992,
         "02a0d219f281b9665bc10c8768649403b2eebbbf4b44c627041d948e0de11bb4"),
        ("Encoder.mlmodelc/analytics/coremldata.bin", 243,
         "d87101d824d6723cf95304da33755c3c60e762663b9ef2b0c4bd0aa166a09a0d"),
        ("Encoder.mlmodelc/coremldata.bin", 514,
         "397a84a4062f563cbc5f56077c674f09a61d85be5090f61d2f1932afb92ac0fe"),
        ("Encoder.mlmodelc/model.mil", 1002653,
         "f5d601568a4171d99a314c0fe3f6bc67715da2623732a3fb566e050ea83e5848"),
        ("Encoder.mlmodelc/weights/weight.bin", 594211328,
         "315ba01f33cadbf601d43ac7f5c86208b7aa75fdaa34705c9869d5abe3521c9b"),
        ("JointDecisionv3.mlmodelc/analytics/coremldata.bin", 243,
         "68d38ca646aebafa7a9329e2efda50f5767c49e89fdb5f77f212072bb66f97c4"),
        ("JointDecisionv3.mlmodelc/coremldata.bin", 592,
         "5e3af5a4ce686f6c237cadbd9284e10d333bc0e1546633cd0e430e6194044bc4"),
        ("JointDecisionv3.mlmodelc/model.mil", 11777,
         "791b3c3cf3eb2079c84623fc880f6bba008d1366e5f8b03e9a8ed8bd4d7194a0"),
        ("JointDecisionv3.mlmodelc/weights/weight.bin", 12642764,
         "3f310b85b82341c53ec383025ab094a4e462ee1c592e1ad7c6bfe39cff66ca25"),
        ("Preprocessor.mlmodelc/analytics/coremldata.bin", 243,
         "c9beeb989c8d66f8be11df59bc6df277ec76cee404f6865b46243835ef562f6d"),
        ("Preprocessor.mlmodelc/coremldata.bin", 486,
         "dbde3f2300842c1fd51ef3ff948a0bcffe65ffd2dca10707f2509f32c1d65b1d"),
        ("Preprocessor.mlmodelc/metadata.json", 2841,
         "2a98699e22d279dd37fa1d238aeb1c6db1df0d6fad687775324157689d8f3acf"),
        ("Preprocessor.mlmodelc/model.mil", 28181,
         "4b8518a956450fec57f06c2a21bdffc26973f7f1fa6842fb38fe917f896b6b93"),
        ("Preprocessor.mlmodelc/weights/weight.bin", 491072,
         "129b76e3aeafa8afa3ea76d995b964b145fe83700d579f6ff42c4c38fa0968ea"),
        ("parakeet_vocab.json", 151122,
         "7ec60e05f1b24480736ec0eed40900f4626bce1fa9a60fd700ec7e2a59198735"),
    ]

    private static let reduxFiles: [Entry] = [
        ("Decoder.mlmodelc/analytics/coremldata.bin", 243,
         "7f24e7248d57024c6f1c5a2ea306f4a6a89db45a363218523bb6410c4b1aecf0"),
        ("Decoder.mlmodelc/coremldata.bin", 560,
         "422da51d983e93a3e48cd6d46a17d6c32844452414c8e242fb0caaca2b8af5ed"),
        ("Decoder.mlmodelc/model.mil", 13110,
         "956f600207f88396017ca5c96cfa3acd5bfee60835a5b44b762e033a8fb28955"),
        ("Decoder.mlmodelc/weights/weight.bin", 23604992,
         "6c6c88c23ee5492a6b229e8cc636ddadb2b01ae0dd559d9cb63123bebf507d77"),
        ("Encoder.mlmodelc/analytics/coremldata.bin", 243,
         "7862e972e09315df099d4bfd320743bf106acbf7fe4343317f9de45b0635d7b7"),
        ("Encoder.mlmodelc/coremldata.bin", 506,
         "ca0b212fe3c06c3ccd35e508fa61e4dfaad19dd0c55b82e4f5bf8711e7758fd9"),
        ("Encoder.mlmodelc/model.mil", 965906,
         "165487e314ed93c4a44dfec99d57be4e436e7c3dba6eef49fd3f0daf9de6d0d4"),
        ("Encoder.mlmodelc/weights/weight.bin", 182389312,
         "adbb5550dc6488717d3a1407b53122fbdb1af5e99c330ee20f8d8cfd9ec49252"),
        ("JointDecisionv3.mlmodelc/analytics/coremldata.bin", 243,
         "fc857a756b8c9c9f31aa9e1062766cc0a82ac035ef369d6e1cbe97184921479c"),
        ("JointDecisionv3.mlmodelc/coremldata.bin", 592,
         "611ea653e2adede7cc1cfe70da36296844f97e95e2c7dd961d45230e5599389d"),
        ("JointDecisionv3.mlmodelc/model.mil", 11777,
         "791b3c3cf3eb2079c84623fc880f6bba008d1366e5f8b03e9a8ed8bd4d7194a0"),
        ("JointDecisionv3.mlmodelc/weights/weight.bin", 12642764,
         "73b0288acd115fc4c36038f66b6cbf49233182488febf5d8c787bea4009535f7"),
        ("Preprocessor.mlmodelc/analytics/coremldata.bin", 243,
         "c9beeb989c8d66f8be11df59bc6df277ec76cee404f6865b46243835ef562f6d"),
        ("Preprocessor.mlmodelc/coremldata.bin", 486,
         "dbde3f2300842c1fd51ef3ff948a0bcffe65ffd2dca10707f2509f32c1d65b1d"),
        ("Preprocessor.mlmodelc/metadata.json", 2841,
         "2a98699e22d279dd37fa1d238aeb1c6db1df0d6fad687775324157689d8f3acf"),
        ("Preprocessor.mlmodelc/model.mil", 28181,
         "4b8518a956450fec57f06c2a21bdffc26973f7f1fa6842fb38fe917f896b6b93"),
        ("Preprocessor.mlmodelc/weights/weight.bin", 491072,
         "129b76e3aeafa8afa3ea76d995b964b145fe83700d579f6ff42c4c38fa0968ea"),
        ("parakeet_vocab.json", 151122,
         "7ec60e05f1b24480736ec0eed40900f4626bce1fa9a60fd700ec7e2a59198735"),
    ]

    private static let qwenSmallFiles: [Entry] = [
        ("config.json", 449,
         "4db4cb0d6cca5483883728e68ea94fb2641fb145fb3e122a111e10514218e385"),
        ("decoder.mlmodelc/analytics/coremldata.bin", 243,
         "9e3b803d66f7bb9561eae5daab97f7c744ad4d46462c76980d144a8532267e02"),
        ("decoder.mlmodelc/coremldata.bin", 2147,
         "954253ed6912b4832a84eb4d5493f9b8632e22d1caabc7dce154bb4376bb0a80"),
        ("decoder.mlmodelc/metadata.json", 17991,
         "09645aa0c9d287e56a2aed22763385c464168c4e9ad08ba41889fa9193c00b74"),
        ("decoder.mlmodelc/model.mil", 703532,
         "bad5f1d2bc7ac4f147da713793be88eb4ba7052ef473d645f0f0a91a8c6b5185"),
        ("decoder.mlmodelc/weights/weight.bin", 596565440,
         "81068a122be724803230e522dce1a9fabc5e8b93e66e8e243b4ac9c94bc70d26"),
        ("embedding.mlmodelc/analytics/coremldata.bin", 243,
         "8d8fdb29b9fe191aab97dc2863cd824e9e3477b8d14e791b4397052654981682"),
        ("embedding.mlmodelc/coremldata.bin", 315,
         "4d598b80e6079af522d944ff83209db3bc7934511b4217f7d4968fc248d2426b"),
        ("embedding.mlmodelc/metadata.json", 1587,
         "4b657d67f13dbc4735ffc3a5a8ac2af5ced75faf1e78fa4903513a37fada26e9"),
        ("embedding.mlmodelc/model.mil", 1161,
         "8cc48f12759c33c11407ee4ace5008d8be0a382d8afa16862e28d963156bad9b"),
        ("embedding.mlmodelc/weights/weight.bin", 155583168,
         "e3c98211cd573376f8a2f3a41bab50581fb66d9657e407938db52d288f7df5e7"),
        ("encoder.mlmodelc/analytics/coremldata.bin", 243,
         "8665e291775d8d400ad24bc5f9ede0f7df60b0a537cf52d6f87243575f98e6a1"),
        ("encoder.mlmodelc/coremldata.bin", 396,
         "f5470040cbcc26e6007e8a501ab583af6b9c5ceddf9d5c13878f5e60095787b5"),
        ("encoder.mlmodelc/metadata.json", 2352,
         "91d99e25fd00893287185ea43780f49d8d64c4bec8993e2cb2666be4495e86ff"),
        ("encoder.mlmodelc/model.mil", 251387,
         "80fc1918a5aa27c7c354e2e83e9d74c297938279fef565041a08a9925eaa6ab4"),
        ("encoder.mlmodelc/weights/weight.bin", 188022528,
         "a29c0c23156c1eb705648b5f6238934a4932dcfcdce5df59ec4e1f3a04bf422d"),
    ]

    private static let qwenLargeFiles: [Entry] = [
        ("config.json", 449,
         "aec1fe5ec8266e3169fb8f79df6a92a4a09782cb2432a462f6bfd7724a8e8815"),
        ("decoder.mlmodelc/analytics/coremldata.bin", 243,
         "937ad6307fed3429b1033c1a6145c519836d94e3dca7a3381b8815698f4b8916"),
        ("decoder.mlmodelc/coremldata.bin", 2147,
         "51c4ae2b99c81f98ad6fe07c8aa194d047af3af514e5115066c12d2ac9b6ca8d"),
        ("decoder.mlmodelc/metadata.json", 17991,
         "b08b889f29468e7b517057167a445e1c84f17424486aab7cead8a4b1ec9dc707"),
        ("decoder.mlmodelc/model.mil", 703770,
         "0f5a58ec830d10e5f7089e0aa4bcc3aba25e11bef4c295ff72397c54d2c75d0c"),
        ("decoder.mlmodelc/weights/weight.bin", 1721155008,
         "f42d91cae3197fe4e634729a050d0b8c8d6cece0420c293081d4105b685fc255"),
        ("embedding.mlmodelc/analytics/coremldata.bin", 243,
         "7b5ee23cc7116715d6ca827a24210a6762c1724023e1c9a75cd8faac61216405"),
        ("embedding.mlmodelc/coremldata.bin", 315,
         "57d273ff0cce4f971347028e6676acdce8984bbfcd17b561393c3c95b1c75e85"),
        ("embedding.mlmodelc/metadata.json", 1587,
         "9c8ef4b457bb9296264bac3c796da4902a1adf54d1a2da8428477c9d27475df8"),
        ("embedding.mlmodelc/model.mil", 1161,
         "eeb3ddb7ea373d686cfff1e63d5bc239611875ff6f76fc44e57972bc1cb3c427"),
        ("embedding.mlmodelc/weights/weight.bin", 311165632,
         "4309436027bba0a11e38125a3596744f1e7559c19dfc0bdf36a7a83779627188"),
        ("encoder.mlmodelc/analytics/coremldata.bin", 243,
         "8083340631fcea4e38188860f273f0274314132bc794fc807e5f04cf2ac40478"),
        ("encoder.mlmodelc/coremldata.bin", 396,
         "c58e0ef74caa83d0a640a8b32fb0c47f49953009d3e7f72833f90e6c63e2c280"),
        ("encoder.mlmodelc/metadata.json", 2352,
         "ecfaa555170203e7eb8e52d16d4520fa5ef73e59f3b87b356410a08e37c76076"),
        ("encoder.mlmodelc/model.mil", 331929,
         "26d46ebfc2b6be64fb06704587b2e44c5210d95d65fcf195049022b0c045f1cb"),
        ("encoder.mlmodelc/weights/weight.bin", 319454208,
         "28340f73a40579091e8dd320fc3b1c5e33ad6e86fad76c40b9b516f07b9b5c77"),
    ]

    private static let qwenTokenizerFiles: [Entry] = [
        ("merges.txt", 1671853,
         "8831e4f1a044471340f7c0a83d7bd71306a5b867e95fd870f74d0c5308a904d5"),
        ("vocab.json", 2776833,
         "ca10d7e9fb3ed18575dd1e277a2579c16d108e32f27439684afa0e10b1440910"),
    ]
}
