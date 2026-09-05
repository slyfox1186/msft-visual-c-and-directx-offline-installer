@{
    VisualCpp = @{
        '2005' = @{
            Uri = @{
                x86 = 'https://download.microsoft.com/download/8/b/4/8b42259f-5d70-43f4-ac2e-4b208fd8d66a/vcredist_x86.EXE'
                x64 = 'https://download.microsoft.com/download/8/b/4/8b42259f-5d70-43f4-ac2e-4b208fd8d66a/vcredist_x64.EXE'
            }
            Arguments = @('/q', '/r:n')
            Sha256 = @{
                x86 = '8648c5fc29c44b9112fe52f9a33f80e7fc42d10f3b5b42b2121542a13e44adfd'
                x64 = '4487570bd86e2e1aac29db2a1d0a91eb63361fcaac570808eb327cd4e0e2240d'
            }
        }
        '2008' = @{
            Uri = @{
                x86 = 'https://download.microsoft.com/download/5/D/8/5D8C65CB-C849-4025-8E95-C3966CAFD8AE/vcredist_x86.exe'
                x64 = 'https://download.microsoft.com/download/5/D/8/5D8C65CB-C849-4025-8E95-C3966CAFD8AE/vcredist_x64.exe'
            }
            Arguments = @('/q', '/r:n')
            Sha256 = @{
                x86 = '8742bcbf24ef328a72d2a27b693cc7071e38d3bb4b9b44dec42aa3d2c8d61d92'
                x64 = 'c5e273a4a16ab4d5471e91c7477719a2f45ddadb76c7f98a38fa5074a6838654'
            }
        }
        '2010' = @{
            Uri = @{
                x86 = 'https://download.microsoft.com/download/1/6/5/165255E7-1014-4D0A-B094-B6A430A6BFFC/vcredist_x86.exe'
                x64 = 'https://download.microsoft.com/download/1/6/5/165255E7-1014-4D0A-B094-B6A430A6BFFC/vcredist_x64.exe'
            }
            Arguments = @('/passive', '/norestart')
            Sha256 = @{
                x86 = '99dce3c841cc6028560830f7866c9ce2928c98cf3256892ef8e6cf755147b0d8'
                x64 = 'f3b7a76d84d23f91957aa18456a14b4e90609e4ce8194c5653384ed38dada6f3'
            }
        }
        '2012' = @{
            Uri = @{
                x86 = 'https://download.microsoft.com/download/1/6/B/16B06F60-3B20-4FF2-B699-5E9B7962F9AE/VSU_4/vcredist_x86.exe'
                x64 = 'https://download.microsoft.com/download/1/6/B/16B06F60-3B20-4FF2-B699-5E9B7962F9AE/VSU_4/vcredist_x64.exe'
            }
            Arguments = @('/install', '/passive', '/norestart')
            Sha256 = @{
                x86 = 'b924ad8062eaf4e70437c8be50fa612162795ff0839479546ce907ffa8d6e386'
                x64 = '681be3e5ba9fd3da02c09d7e565adfa078640ed66a0d58583efad2c1e3cc4064'
            }
        }
        '2013' = @{
            Arguments = @('/install', '/passive', '/norestart')
            Sha256 = @{
                x86 = '53b605d1100ab0a88b867447bbf9274b5938125024ba01f5105a9e178a3dcdbd'
                x64 = 'a4bba7701e355ae29c403431f871a537897c363e215cafe706615e270984f17c'
            }
        }
        v14 = @{
            Arguments = @('/install', '/passive', '/norestart')
            MinimumVersion = '14.51.36247.0'
        }
    }
    DirectX = @{
        Uri = 'https://download.microsoft.com/download/8/4/a/84a35bf1-dafe-4ae8-82af-ad2ae20b6b14/directx_Jun2010_redist.exe'
        Sha256 = '053f76dcbb28802e23341b6a787e3b0791c0fa5c8d4d011b1044172dbf89c73b'
    }
}
